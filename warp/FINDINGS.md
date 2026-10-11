# WARP bypass — findings log

Append-only. Newest last. Measurements, not guesses; each entry says what was
actually tested and what it proved.

## Environment note (2026-10-10)

The Linux host (`192.168.60.78`) runs two interfaces: `enp4s0f3u1u1u3` (wired,
the normal home network) and `wlo1` (10.42.0.1, the hotspot the phones attach
to). The phones reach the internet through whichever network the hotspot is
joined to. **The host's own connectivity therefore does not necessarily match a
phone's** — see "host was on the wrong network" below. This has already caused
one wrong conclusion.

## Confirmed working

- **Registration over pinned TLS, on-device (3GS / iOS 6.1.6).**
  `POST https://api.cloudflareclient.com/v0a2156/reg` -> HTTP 200 with a usable
  interface + peer config. Verified in `/tmp/legacymusic.log`.

- **Crypto and handshake.** 29/29 self-tests: SHA-256, HMAC, HKDF,
  ChaCha20-Poly1305 (IETF), X25519, BLAKE2s, base64, a full Noise IKpsk2 round
  trip, 200 fuzzed handshakes, and a bit-flip sweep with 0/4032 accepted.

- **On-device probe (12-173+debug), run on the BLOCKING network:**
  ```
  1. UDP DNS (1.1.1.1:53): REPLY received (rcode 0)   -> UDP egress works
  2. WireGuard (162.159.192.3:2408): no reply after 6s -> WARP port filtered
  3. TCP control (engage.cloudflareclient.com): HTTP 403 -> TCP/TLS fine
  ```

## The blocking is specific: the WARP IP RANGE, not UDP

Host-side HTTP/3 (QUIC/UDP 443) reachability, by destination IP:

| Destination | HTTP/3 |
|---|---|
| 104.16.133.229 (cloudflare.com) | **301 OK** |
| 172.64.80.1 (cloudflare.com)   | **301 OK** |
| 162.159.192.1 (engage)         | fails |
| 162.159.192.3 (engage)         | fails |

So QUIC/UDP 443 works fine to Cloudflare generally. What is filtered is
**162.159.192.0/21** — the range Cloudflare uses for WARP/WARP-MASQUE anycast.

### Why MASQUE does not rescue this

MASQUE runs over HTTP/3, so it needs QUIC — to the same blocked range.

- `engage.cloudflareclient.com` resolves to **162.159.192.1** (A) — blocked.
- Forcing that hostname to non-WARP Cloudflare IPs (104.16.x, 172.64.x) over
  HTTP/3 gets **no response at all**, while `cloudflare.com` over the very same
  IPs returns 301. So Cloudflare serves MASQUE only on the WARP anycast IPs;
  it is not merely an SNI/edge-routing quirk we can redirect around.
- MASQUE over HTTP/2 (TCP) is not offered: an HTTP/2 `CONNECT` with
  `:protocol: connect-udp` returns Cloudflare's generic **400 Bad Request**,
  i.e. the TCP path reaches Cloudflare but is not speaking MASQUE.

### Conclusion

On this network, **every Cloudflare WARP data path is blocked**:

- WireGuard/UDP (2408/500/1701/4500) — filtered
- MASQUE/HTTP-3 — filtered (same IP range, and it is the only place served)
- MASQUE/HTTP-2 over TCP — not offered by Cloudflare

Registration keeps working because it is ordinary HTTPS to
`api.cloudflareclient.com`, which is not in the filtered range. That is why the
app could register successfully and still be unable to carry any traffic.

Getting WARP itself to work here would require evading an IP-range filter
(e.g. a VPN that changes the source address). That is a different project from
the one that was asked for, so it is flagged rather than attempted.

## Corrections made along the way

- Concluded "UDP to WARP is blocked" while testing from the host on the
  *unblocked* network (YouTube CDN returned HTTP 200 at the time). Re-measured
  on the device; the verdict held, but the original evidence was not valid.
- Concluded the iOS 6 certificate chain needed pinning, based on `curl` exit
  60. curl uses its own CA bundle, not the system trust store that
  NSURLConnection uses, so that evidence did not prove what it claimed.
- Suggested MASQUE as the escape hatch before checking whether its QUIC
  transport is reachable. It is not.
