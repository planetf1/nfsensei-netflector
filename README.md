# netflector (pkg:netflector) — nfSensei lab package

SSDP (UPnP) discovery reflection between VLANs, wrapping the
[netflector](https://github.com/netflector/netflector) program (v0.18.1, BSD-2-Clause,
bundled for x86_64 and aarch64 under `bin/`).

Built as a lab package following the `mdns-bridge` pattern. It exists because the core
mDNS Repeater's `reflect_ssdp` re-multicasts responses with the source rewritten and never
answers the searcher directly (unicast), so spec-compliant clients (e.g. the Sonos app)
cannot discover devices across VLANs. netflector proxies each searcher's unicast reply.

## Traps this package encodes (from the nfSensei maintainer)

1. **One relay per protocol.** The `before_commit` interceptor (`lua/validate.lua`)
   refuses a commit that turns this on while the core mDNS Repeater's `Reflect SSDP` is
   on — both would listen on UDP 1900 of the same interfaces. Keep the Repeater for mDNS
   (avahi) with Reflect SSDP off.
2. **The device's answer is a new packet to the firewall.** The manifest declares an
   input rule accepting UDP from the resolved device addresses (any port) plus an
   input rule for UDP 1900 on the listed interfaces. Devices are configured by MAC
   (stable) and resolved to current IPs dynamically — neighbor table, then DHCP leases,
   then last-known state — at every commit, boot and a 10-minute schedule, so no fixed
   IPs are needed. `nf_core.sync_firewall` fills both nft sets. Nothing is opened
   toward any other network.
3. **Run as a service of the package, not as root.** The manifest declares a supervised
   service; the rendered configuration sets `user = <run_as>` so netflector drops
   privileges itself once its captures are open (it refuses root). The account is created
   at install.

## Layout

- `nfpack.yaml` — manifest: sidebar (Services, labs preview), Settings/Status tabs,
  lifecycle hooks, before_commit interceptor, restart action, dashboard widget,
  firewall resources (two nft sets + two input rules), capabilities, supervisor service
- `schema.yaml` / `defaults.yaml` — configuration schema and defaults (installs off;
  device MAC defaults are empty — every box configures its own devices)
- `lua/nf_env.lua` — host environment (SDK wrapper)
- `lua/nf_core.lua` — install/apply/boot/refresh/restart/snapshot/health/uninstall/validate/render_conf/resolve_speakers
- `lua/on_check.lua` — scheduled (10 min) device re-resolution
- `lua/*.lua` — thin hook wrappers
- `tests/netflector_test.lua` — `nfpack test netflector` (MockLuaHost, no daemon needed)

## Develop

```
nfpack lint netflector && nfpack test netflector
nfpack watch netflector     # re-run lint + test on every change
```

## Sonos

Sonos apps need three things across segments, and this package provides all three:

1. **Reflection** - enable the package with the client interface listed first and your players' MAC
   addresses under Device MAC Addresses.
2. **Keep source** - turn on Keep Device Source Address (`ssdp_keep_source`). Sonos apps connect to
   the address a reply came from rather than reading LOCATION, so replies must arrive from the
   players' own addresses. Windows clients are the exception: they accept SSDP only from their own
   subnet, so leave it off if they rely on discovery.
3. **Event callback ports** - set Event Callback Ports to `3400` and `3401`. Sonos apps subscribe
   with a CALLBACK URL on the client segment (observed: port 3401 on iOS), and the players open TCP
   back to it to push events. A block between the segments drops those connections and the app
   reports "unable to connect" after discovering the players.

The **Apply Sonos preset** action stages items 2 and 3 into the candidate configuration; add your
players' MAC addresses and commit.

The program (netflector 0.18.1) ships bundled in `bin/<arch>/` for x86_64 and aarch64, so
installs are self-contained and work offline. It is the upstream BSD-2-Clause program; see
LICENSE.netflector.

## Limitations: Windows vs Sonos

- **keep_source is a per-segment trade-off.** Sonos apps need it ON (they connect to the
  address a reply came from); Windows clients need it OFF (Windows accepts SSDP only from
  its own subnet, and keep_source delivers replies from the device's off-subnet address).
  One reflector entry cannot serve both on the same client segment, and this package
  applies the setting to all of its entries - a mixed Windows+Sonos client segment is not
  served by this version. netflector itself supports the option per entry.
- **Event callback ports are device-specific.** The forward rule opens only the configured
  ports (Sonos: 3400/3401) from the device set to the client interfaces; devices with
  different callback ports need those ports configured.
- **SSDP only.** mDNS reflection stays with the core mDNS Repeater (avahi); this package
  refuses to run alongside the core Reflect SSDP (one relay per protocol).

Tested with the Sonos S1 controller on iOS. S1 and S2 use the same UPnP mechanism; if an app version
uses different callback ports, they are configurable.
