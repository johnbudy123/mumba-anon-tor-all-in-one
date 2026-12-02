# Mumba-Anon Control Panel

A terminal control panel for Linux Mint / Ubuntu that turns Tor and AnonSurf on and off
without leaving the machine without a network afterwards.

The core problem it solves: AnonSurf is built for Parrot/Kali. It rewrites
`/etc/resolv.conf`, inserts NAT redirect rules and leaves them behind on stop. On Mint
and Ubuntu that typically means DNS dies the moment you switch it off, and repeated
on/off cycles pile up duplicate rules until even `127.0.0.1:9050` stops answering.
This panel snapshots the working network state before touching anything, restores it
deterministically afterwards, and rolls back automatically if a start attempt fails.

---

## Requirements

- Linux Mint or Ubuntu (systemd + NetworkManager)
- Root (the script re-executes itself through `sudo`)
- Packages: `tor`, `iptables`, `iproute2`, `curl`, `macchanger`, `secure-delete`
- `anonsurf` binary — installed manually, see **Installing AnonSurf** below

The panel deliberately does **not** add Kali or Debian repositories to Mint and does not
pipe an upstream installer into a shell. If `anonsurf` is absent, Tor-only mode and all
network tooling still work.

---

## Install

```bash
chmod +x surfanon.sh
sudo ./surfanon.sh

Optional, for convenience:
bash

sudo install -m 755 surfanon.sh /usr/local/bin/mumba-anon

Menu option 13 installs and verifies the dependency set.
Installing AnonSurf
bash

sudo apt install -y git build-essential
git clone https://github.com/ParrotSec/anonsurf
cd anonsurf
sudo make install

If you build a .deb instead, drop it at /tmp/kali-anonsurf.deb and run option 13;
the panel will pick it up. Review the source first — you are trusting it with your
traffic.
Usage

Run the script and pick a number. Everything is English, root-only, and every action
returns to the menu after a confirmation prompt.
#	Action	Notes
1	ALL ON	Preflight, Tor warm-up, AnonSurf start, verification, auto-rollback
2	ALL OFF	Stops everything and restores firewall + DNS from snapshot
3	AnonSurf ON	Same guarded path as ALL ON, no Tor pre-warm banner
4	AnonSurf OFF	Restore instead of a bare anonsurf stop
5	Tor ON	Starts Tor and waits for 100% bootstrap
6	Tor OFF	Stops both Tor units
7	Status + IP check	Shows state, bootstrap %, exit IP, SOCKS test
8	Restore now	Emergency restore, works whether AnonSurf is on or off
9	New identity	anonsurf change — new exit node
10	MAC manager	Randomize or restore the interface MAC
11	Hostname	Validated rename via hostnamectl
12	Network info	Interfaces, routes, DNS, current resolv.conf
13	Install manager	Installs dependencies, checks for AnonSurf
14	Diagnostics	Unit status, listeners, bootstrap, NAT table, Tor log
0	Exit	
How the safety logic works

    Preflight. Option 1 refuses to run unless normal internet already works, so you
    never start from a broken base.
    Clean slate. If the marker file exists or 9040/9050 rules are still present,
    the panel restores first and re-checks connectivity.
    Snapshot. Before any change it stores iptables-save, ip6tables-save, the exact
    nature of /etc/resolv.conf (symlink target or file contents), and the active
    NetworkManager connection name under /var/lib/mumba-anon (mode 0700).
    Tor warm-up. Tor is brought to Bootstrapped 100% while DNS is still normal, so
    guards and consensus are cached on disk. This avoids the DNS deadlock where
    resolv.conf points at 127.0.0.1 but DNS can only work through a circuit Tor does
    not have yet.
    Redirect + watchdog. AnonSurf is applied, then Tor bootstrap is re-checked and
    Tor restarted once if the circuit dropped. Loopback port 9050 is probed.
    Verify or roll back. Both the SOCKS path and transparent routing must answer. If
    both fail, the panel restores the snapshot itself — you are never left stranded.
    Restore. anonsurf stop, iptables-restore from snapshot (with per-rule cleanup
    as fallback), resolv.conf symlink or contents reinstated, systemd-resolved
    restarted, DNS cache flushed, NetworkManager connection re-applied and reloaded,
    connectivity retried twice.

Files used
Path	Purpose
/var/lib/mumba-anon/iptables.rules	IPv4 snapshot
/var/lib/mumba-anon/ip6tables.rules	IPv6 snapshot
/var/lib/mumba-anon/resolv.conf	Saved DNS contents (non-symlink case)
/var/lib/mumba-anon/resolv.mode	symlink:<target> or file
/var/lib/mumba-anon/nm.conn	Active connection to re-apply
/var/lib/mumba-anon/anonsurf.active	Marker: session considered open

Delete the directory to force a fresh snapshot on the next run.
Troubleshooting

Network dead after switching off — option 8. If that does not help, reconnect the
interface in NetworkManager or reboot; option 8 also retries through a NetworkManager
reload by itself.

Tor stuck below 100% — run option 14 and read the log tail. Common causes: wrong
system clock, a bad torrc drop-in, ISP-level Tor blocking, or no internet at all.

9050 times out instead of refusing — dropped packets, i.e. stale rules. Option 8,
then option 1.

Docker rules missing after restore — expected if no snapshot existed and the fallback
per-rule cleanup ran. Restart the Docker daemon.

Hostname change not visible — close and reopen the terminal.
Limitations

    iptables-legacy and iptables-nft are not interchangeable; the panel uses whichever
    iptables resolves to, so do not mix backends mid-session.
    The snapshot restores firewall state, not services. Custom rules added while AnonSurf
    was active are lost on restore.
    Only the active connection is recorded; multi-homed setups may need a manual reconnect.
    MAC randomization disconnects the link briefly and NetworkManager may re-randomize or
    reset it.
    AnonSurf itself is third-party and not audited here.

Uninstall
bash

sudo rm -f /usr/local/bin/mumba-anon
sudo rm -rf /var/lib/mumba-anon

Optionally sudo apt purge tor macchanger and remove AnonSurf with the instructions from
its own repository.

Two things worth knowing before you rely on it: the panel protects against its own failures, not against a broken `torrc` or a blocked network — option 14 is where you diagnose those. And option 2 restores the firewall wholesale, so anything you added while AnonSurf was running disappears with it.
