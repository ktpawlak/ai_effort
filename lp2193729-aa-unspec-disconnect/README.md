# LP#2193729 — AppArmor denies UDP `connect(AF_UNSPEC)` for snaps (Firefox DNS broken)

Launchpad: https://bugs.launchpad.net/linux/+bug/2193729
Related: CVE-2026-139110, LP#2191508 (the backport that caused it on resolute)
Status: root-caused, SAUCE fix written and validated on stonking (7.3) and resolute (7.0);
not yet submitted to the kernel-team list.

---

## Symptom

Since `7.3.0-23-generic` (26.10 stonking), the Firefox snap can't resolve names on hosts
with a global IPv6 address. Every lookup fails with:

```
apparmor="DENIED" operation="connect" class="net" profile="snap.firefox.firefox"
  ... family="inet6" sock_type="dgram" protocol=17 requested="connect" denied="connect"
```

glibc `getaddrinfo()` (RFC 3484 sorting) opens a UDP probe socket. It does `connect()` to
each candidate address and then `connect(AF_UNSPEC)` to disconnect again. The disconnect
returns `EPERM`, so resolution fails. Hosts without IPv6 never take this path, which is why
the bug looks environment dependent.

## User-visible impact: the app really crashes (SIGABRT in glibc)

The denial doesn't just make the lookup fail: it **aborts the process**. Here is the path in
glibc 2.43 `nss/getaddrinfo.c` (core26, which the Firefox snap uses; host glibc is the same):

1. The RFC 3484 sort reuses one UDP probe socket. Before each candidate it calls
   `connect(AF_UNSPEC)` and **ignores the return value** (line ~2477).
2. The disconnect gets EPERM, so the socket stays connected with its **native IPv6** source
   address.
3. When the next candidate is IPv4, glibc connects the same IPv6 socket to it and reads the
   source with `getsockname()`. It then runs `assert(IN6_IS_ADDR_V4MAPPED(...))` (line 2534) →
   `Fatal glibc error: getaddrinfo.c:2534 ... assertion failed` → `abort()`.
   `sock_seq.py` shows this stale state on affected kernels:
   `connect(::ffff:8.8.8.8) = 0 local=fc42:…::1`.

Trigger conditions:
* the process is confined by a profile compiled with an af_inet ABI (any strict snap);
* the host has a global IPv6 address;
* the lookup is AF_UNSPEC and returns an **AAAA result before an A result**. The order depends
  on the DNS answer: `www.google.com` and `www.mozilla.org` crash, while `example.com`
  (A first) doesn't. Host `nss-resolve` tends to put A first; inside snaps
  `nss_dns` is used.

Firefox: the lookup runs in the parent process (thread `DNS Resolver #N`, which is the hex `comm`
in the reporter's audit line). The **whole browser dies** ("Exiting due to channel error" from the
children), a minidump is written to `~/snap/firefox/common/.mozilla/firefox/Crash Reports/`,
and the Mozilla Crash Reporter dialog appears. Mozilla hostnames are dual-stack, so this can
happen right after startup or on the first navigation. Headless `--screenshot` exits with
**6 (SIGABRT)**.

Quick crash demo that works with any snap, needs no browser, and runs on an affected kernel with IPv6:
```bash
echo 'getent ahosts www.google.com' > ~/gai.sh       # snap /tmp is private, use $HOME
snap run --shell firefox -c "sh $HOME/gai.sh"
# -> Fatal glibc error: getaddrinfo.c:2534 ... Aborted (core dumped)
```
In the reporter's dmesg every `connect` denial comes from Firefox `DNS Resolver` threads.
Telegram only shows harmless file denials, and nothing points to flatpak. Flatpak apps aren't
confined by snap AppArmor profiles, and I didn't test them.

## Root cause

| | |
|---|---|
| Upstream commit | `049760746597` "apparmor: mediate AF_UNSPEC socket disconnects" (shaos, acked by J. Johansen), CVE-2026-139110, merged for 7.4-rc1 via `apparmor-pr-2026-10-29` |
| Upstream "Fixes:" | `89ac6aa752ec` (v7.3-rc1), which added an unconditional `return 0` for AF_UNSPEC |
| stonking | `fa8c71683638`, via stable 7.3.6, first in **Ubuntu-7.3.0-23.23** (15.15 is fine) |
| resolute | `b5900d4acf30` (BugLink 2191508, Canonical backport), first in **Ubuntu-7.0.0-57.57** (56.56 is fine) |

The change replaced `return 0` with `return aa_sk_perm(OP_CONNECT, AA_MAY_CONNECT, sock->sk)`
in `aa_inet_connect_perm()` (`security/apparmor/af_inet.c`).

Upstream has no fine-grained inet mediation, so there `aa_sk_perm()` is correct. **Ubuntu
does have it:** SAUCE "apparmor5.1.0 [10/25]" advertises `features/network_v8/af_inet`.
When a profile is compiled against an ABI that has `af_inet` (snapd's 4.0-ip, 5.0 and
5.0-interface ABIs; the snapd-vendored parser is 5.0.2), the parser (`parser/network.cc`
`gen_net_rule`) behaves like this:

* It attaches only `AA_CONT_MATCH` and create permissions to the family/type state, and
  nothing at all to the protocol state.
* It grants connect/send/receive only after it has matched peer conditions (port, IP, label),
  then `CMD_ADDR`, then local conditions.

`aa_sk_perm()` → `profile_af_perm()` → `aa_match_to_prot()` stops at the protocol state and
finds no permissions there. So **every** disconnect is denied, even under
`network inet6 dgram,`. Profiles built with ABI 4.0, or with the system parser (6.0.0~alpha1,
which doesn't use af_inet here), aren't affected.

## Fix (no revert)

`UBUNTU: SAUCE: apparmor: use fine grained inet mediation for AF_UNSPEC disconnect`

The AF_UNSPEC case now goes through the same fine-grained path as a normal connect
(`sk_has_perm2` + `profile_remote_perm`). The remote address used is the socket's
**current peer** (`map_sock_addr(sock, ADDR_REMOTE, …)`); an unconnected socket gives
-ENOTCONN, which maps to "no address".

* Old-format compat and coarse rules still match (coarse rules include the "no IP" option).
* A profile without network permission, or with `deny network,`, still can't disconnect an
  inherited or pre-connected socket, so the CVE stays fixed.
* `ip=`/`port=` rules now also apply to the disconnect (you can disconnect only from a peer
  you're allowed to connect to).

| Tree | Branch | Commit | Patch |
|---|---|---|---|
| stonking `~/canonical/kernel/ubuntu/stonking/linux/linux-main` | `lp2193729-aa-unspec-disconnect` | `884f9dd71086` (`Fixes: fa8c71683638`) | `patches/stonking-7.3-0001-*.patch` |
| resolute `~/canonical/kernel/ubuntu/resolute/linux/linux-main` | `lp2193729-aa-unspec-disconnect` | `08cca2e5160c` (`Fixes: b5900d4acf30`) | `patches/resolute-7.0-0001-*.patch` |

The resolute version is hand-ported: resolute checks AF_UNSPEC *before* the `addrlen`
check, and I kept that ordering. Both branches are based on `cranky/master-next`.
checkpatch only warns about `BugLink:` and `Co-authored-by:`, which is expected for Ubuntu.

Other kernels: any derivative rebased onto stonking ≥ 23.23 or resolute ≥ 57.57 inherits
the bug, for example linux-aws `7.3.0-1012` (confirmed affected). linux-aws `7.0.0-1021` is
based on 7.0.0-48.48, so it isn't affected yet.

## Validation results

All tests ran on AWS, with snapd 2.78 (vendored parser 5.0.2) and Firefox snap 162.

| Kernel | `min-40-ip` / `snap.firefox.firefox` disconnect | headless Firefox | CVE checks |
|---|---|---|---|
| 7.3.0-15-generic | 0 | ok | — |
| 7.3.0-23-generic | **EPERM** | **exit 6** | — |
| 7.3.0-1012-aws | **EPERM** | — | — |
| 7.3.0-23-generic + fix | 0 | ok | ok |
| 7.0.0-1021-aws (based on -48) | 0 | — | — |
| 7.0.0-56-generic | 0 | ok | — |
| 7.0.0-57-generic | **EPERM** | **exit 6** | — |
| 7.0.0-57-generic + fix | 0 | ok | ok |

`min-40` (ABI 4.0) passes on every kernel; that's the control.

---

## Reproducer: how and where to run it

Everything is in `reproducer/`:

| File | Purpose |
|---|---|
| `runtest.sh` | Full check, prints `PASS`/`FAIL` lines and `RESULT:`; exits 0 only if no regression **and** CVE semantics are intact |
| `sock_seq.py` | UDP v6 socket: connect → AF_UNSPEC → connect → AF_UNSPEC → v4-mapped → AF_UNSPEC → AF_INET (mimics glibc). Prints each return code |
| `sock_cp.py` | CVE check: connects while unconfined, `change_profile`s into a restricted profile, then disconnects |
| `profiles/min-40`, `min-40-ip` | Same minimal profile (`network inet dgram, network inet6 dgram`), loaded with ABI 4.0 (control) and ABI 4.0-ip (triggers the bug) |
| `profiles/min-nonet`, `min-denynet`, `min-peer` | CVE checks: no network rules, `deny network,`, and `network inet6 dgram ip=2a04:4e42::347` |
| `setup_instance.sh` | One-time instance prep: Firefox snap, extra kernels (from -proposed with low pin), GRUB fixes |
| `build_test_kernel.sh` | Builds a patched `bzImage` on the instance, reusing the stock modules and initrd |

### Where

Use any Ubuntu cloud VM with `sudo`, snapd and Python 3 that runs an Ubuntu kernel
advertising `/sys/kernel/security/apparmor/features/network_v8/af_inet`. I used AWS x86_64
instances: stonking at ubuntu@184.36.164.128 and resolute at ubuntu@34.214.218.99.
**The VM doesn't need real IPv6.** `runtest.sh` adds a fake ULA address and default route,
and UDP `connect()` doesn't send any packets.

### How

```bash
# from this repo, copy the reproducer to the instance
rsync -a reproducer/ ubuntu@<ip>:lp2193729-reproducer/
ssh ubuntu@<ip>

# one time: firefox snap, kernels to compare, GRUB one-shot boot support
~/lp2193729-reproducer/setup_instance.sh 7.0.0-56-generic 7.0.0-57-generic
#   (prints GRUB submenu/entry ids)

# boot the kernel under test
sudo grub-reboot '<submenu>><entry>' && sudo reboot      # e.g.
#   'gnulinux-advanced-<uuid>>gnulinux-7.0.0-57-generic-advanced-<uuid>'

# run (about 1 min; --no-firefox skips the browser check)
~/lp2193729-reproducer/runtest.sh
```

Expected output:
* **Affected kernel:** `FAIL: AF_UNSPEC disconnect denied under min-40-ip (LP#2193729 present)`,
  plus the same for `snap.firefox.firefox`, Firefox `exit 6`, `RESULT: FAIL`.
* **Fixed kernel:** every line `PASS`, `RESULT: PASS`. The CVE section must show
  `min-nonet`/`min-denynet` → `Permission denied` and `min-peer` → allowed only for
  `2a04:4e42::347`.
* **Pre-regression kernel** (e.g. 7.0.0-56, 7.3.0-15): the regression checks pass, but the CVE
  section reports `FAIL … expected EPERM (CVE fix lost!)` for `min-nonet`/`min-denynet`/`min-peer`
  because those kernels still have CVE-2026-139110 (every disconnect allowed). That's expected.

Single manual check (no script):
```bash
S=/snap/snapd/current/usr/lib/snapd
sudo $S/apparmor_parser --config-file=$S/apparmor/parser.conf --base=$S/apparmor.d \
     --policy-features=$S/apparmor.d/abi/4.0-ip -r profiles/min-40-ip
sudo aa-exec -p min-40-ip -- python3 /tmp/sock_seq.py   # needs global IPv6 (see runtest.sh)
```

### Testing a patched kernel

```bash
scp patches/resolute-7.0-0001-*.patch ubuntu@<ip>:aafix.patch
ssh ubuntu@<ip> '~/lp2193729-reproducer/build_test_kernel.sh 7.0.0-57.57 ~/aafix.patch'
# installs /boot/vmlinuz-7.0.0-57-generic-aafix and prints its GRUB entry; grub-reboot into it
```
On 32–64 vCPUs this takes about 4 minutes, and only `bzImage` is built. It works because:
* `KERNELRELEASE` is forced to the stock value (the Makefile SUBLEVEL, e.g. 7.3.**7**,
  differs from Ubuntu's x.y.**0**), so module vermagic and `/lib/modules` match;
* `MODULE_ALLOW_BTF_MISMATCH=y` is enabled, so the stock modules still load
  ("BTF mismatch" warnings are expected);
* Secure Boot is off on these instances, and module signature enforcement isn't forced.

### Gotchas found along the way

* **AWS cloud images**: `/etc/default/grub.d/40-force-partuuid.cfg` makes `-generic`
  kernels silently fail to boot and fall back to the `-aws` kernel. Move it away and run
  `update-grub` (`setup_instance.sh` does this). Always check `uname -rv` after a reboot.
* resolute's image ships `GRUB_DEFAULT=0`, so `grub-reboot` needs `GRUB_DEFAULT=saved`.
* A negative result needs **both** a global IPv6 address and an explicit `connect(AF_UNSPEC)`.
  An early "AWS kernel not affected" result was wrong for exactly this reason.
* Kernel audit printk is rate-limited (`kauditd_printk_skb: N callbacks suppressed`), so
  denials can be missing from `dmesg`. `runtest.sh` judges by syscall return codes.
* The Firefox `--screenshot` output goes to `/tmp/snap-private-tmp/snap.firefox/tmp/`.
* The profile-load ABI matters: `--policy-features=…/abi/4.0` won't reproduce; `4.0-ip`,
  `5.0` and `5.0-interface` will.

## Possible follow-ups

* Send both SAUCE patches to kernel-team@ (stonking master-next and resolute master-next),
  and to any derivative that already picked up the upstream fix.
* Tell the AppArmor maintainers (J. Johansen) that the upstream fix interacts with the
  Ubuntu fine-grained inet SAUCE. The SAUCE series should carry this fix forward.
