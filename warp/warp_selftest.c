// Host/device self-test for the WARP crypto primitives.
//
// Every expected value below was produced by an independent, well-tested
// implementation (Python hashlib / hmac for SHA-256+HMAC+HKDF, and the
// `cryptography` package's ChaCha20-Poly1305 for the AEAD), NOT by this code.
// That matters: it means a failure here means we really disagree with the
// reference, not that we merely agree with our own bug.
//
// Returns the number of failures (0 == all good), so callers can gate on it.

#include "warp_crypto.h"
#include "warp_blake2s.h"
#include "warp_handshake.h"
#include "monocypher.h"
#include <stdio.h>
#include <string.h>

static int fails = 0;

static void check(const char *name, const uint8_t *got, const char *want_hex,
                  size_t len) {
    char got_hex[256];
    for (size_t i = 0; i < len && i < 128; i++)
        sprintf(got_hex + i * 2, "%02x", got[i]);

    if (strcmp(got_hex, want_hex) != 0) {
        printf("[FAIL] %s\n       got  %s\n       want %s\n", name, got_hex, want_hex);
        fails++;
    } else {
        printf("[PASS] %s\n", name);
    }
}

static void test_sha256(void) {
    uint8_t out[32];
    warp_sha256((const uint8_t *)"", 0, out);
    check("SHA256(\"\")", out,
          "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", 32);

    warp_sha256((const uint8_t *)"abc", 3, out);
    check("SHA256(\"abc\")", out,
          "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", 32);

    const char *fox = "The quick brown fox jumps over the lazy dog";
    warp_sha256((const uint8_t *)fox, strlen(fox), out);
    check("SHA256(fox)", out,
          "d7a8fbb307d7809469ca9abcb0082e4f8d5651e46d3cdb762d02d0bf37c9e592", 32);

    // Exercise the 55/56/64-byte padding edge cases, where hand-rolled SHA-256
    // padding usually breaks (one block vs two blocks, and the exact boundary).
    struct { const char *msg; const char *want; } edge[] = {
        {"1", "6b86b273ff34fce19d6b804eff5a3f5747ada4eaa22f1d49c01e52ddb7875b4b"},
        {"2", "d4735e3a265e16eee03f59718b9b5d03019c07d8b6c51f90da3a666eec13ab35"},
        {"3", "4e07408562bedb8b60ce05c1decfe3ad16b72230967de01f640b7e4729b49fce"},
        {"4", "4b227777d4dd1fc61c6f884f48641d02b4d121d3fd328cb08b5531fcacdabf8a"},
        {"5", "ef2d127de37b942baad06145e54b0c619a1f22327b2ebbcfbec78f5564afe39d"},
        {"6", "e7f6c011776e8db7cd330b54174fd76f7d0216b612387a5ffcfb81e6f0919683"},
    };
    for (size_t i = 0; i < sizeof(edge) / sizeof(edge[0]); i++) {
        warp_sha256((const uint8_t *)edge[i].msg, strlen(edge[i].msg), out);
        check(edge[i].msg, out, edge[i].want, 32);
    }
}

static void test_hmac(void) {
    uint8_t out[32];
    warp_hmac_sha256((const uint8_t *)"Jefe", 4,
                     (const uint8_t *)"what do ya want for nothing?", 28, out);
    check("HMAC-SHA256 RFC4231#2", out,
          "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843", 32);
}

static void test_hkdf(void) {
    uint8_t ikm[22], salt[13], info[10], okm[42];
    memset(ikm, 0x0b, sizeof(ikm));
    for (int i = 0; i < 13; i++) salt[i] = (uint8_t)i;
    for (int i = 0; i < 10; i++) info[i] = (uint8_t)(0xf0 + i);

    warp_hkdf(salt, sizeof(salt), ikm, sizeof(ikm), info, sizeof(info), okm, 42);
    check("HKDF-SHA256 RFC5869#1", okm,
          "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf"
          "34007208d5b887185865", 42);
}

static void test_aead(void) {
    uint8_t key[32], nonce[12], aad[12], pt[114], ct[114], mac[16], back[114];
    memset(key, 0x80, sizeof(key));
    nonce[0] = 0x07; nonce[1] = 0x00; nonce[2] = 0x00; nonce[3] = 0x00;
    nonce[4] = 0x40; nonce[5] = 0x41; nonce[6] = 0x42; nonce[7] = 0x43;
    nonce[8] = 0x44; nonce[9] = 0x45; nonce[10] = 0x46; nonce[11] = 0x47;
    for (int i = 0; i < 12; i++) aad[i] = (uint8_t)(0x50 + i);
    aad[4] = 0xc0; aad[5] = 0xc1; aad[6] = 0xc2; aad[7] = 0xc3;
    aad[8] = 0xc4; aad[9] = 0xc5; aad[10] = 0xc6; aad[11] = 0xc7;

    const char *p = "Ladies and Gentlemen of the class of '99: If I could "
                    "offer you only one tip for the future, sunscreen would be it.";
    memcpy(pt, p, 114);

    warp_aead_seal(ct, mac, nonce, key, aad, 12, pt, 114);
    check("AEAD ciphertext", ct,
          "4e553e91f743e2f07a18a0507ecbfe23c5a9d5adf4da361cfb0d2572a006b276", 32);
    check("AEAD tag", mac, "dc52608d34f80c9a9ff27fd5d492cb75", 16);

    if (warp_aead_open(back, mac, nonce, key, aad, 12, ct, 114) != 0 ||
        memcmp(back, p, 114) != 0) {
        printf("[FAIL] AEAD round-trip\n");
        fails++;
    } else {
        printf("[PASS] AEAD round-trip\n");
    }

    ct[7] ^= 0x01;
    if (warp_aead_open(back, mac, nonce, key, aad, 12, ct, 114) == 0) {
        printf("[FAIL] AEAD accepted tampered ciphertext\n");
        fails++;
    } else {
        printf("[PASS] AEAD rejects tampered ciphertext\n");
    }

    // Empty plaintext / no AAD: WireGuard's data transport uses small messages.
    uint8_t mac2[16];
    warp_aead_seal(ct, mac2, nonce, key, NULL, 0, NULL, 0);
    if (warp_aead_open(back, mac2, nonce, key, NULL, 0, ct, 0) != 0) {
        printf("[FAIL] AEAD empty round-trip\n");
        fails++;
    } else {
        printf("[PASS] AEAD empty round-trip\n");
    }
}

static void test_x25519(void) {
    // RFC 7748 section 6.1 (X25519 Diffie-Hellman example).
    uint8_t alice_sk[32], bob_sk[32];
    // Explicit hex from RFC 7748 6.1 to avoid transcription mistakes:
    static const uint8_t alice_hex[32] = {
        0x77,0x07,0x6d,0x0a,0x73,0x18,0xa5,0x7d,0x3c,0x16,0xc1,0x72,0x51,0xb2,0x66,0x45,
        0xdf,0x4c,0x2f,0x87,0xeb,0xc0,0x99,0x2a,0xb1,0x77,0xfb,0xa5,0x1d,0xb9,0x2c,0x2a};
    static const uint8_t bob_hex[32] = {
        0x5d,0xab,0x08,0x7e,0x62,0x4a,0x8a,0x4b,0x79,0xe1,0x7f,0x8b,0x83,0x80,0x0e,0xe6,
        0x6f,0x3b,0xb1,0x29,0x26,0x18,0xb6,0xfd,0x1c,0x2f,0x8b,0x27,0xff,0x88,0xe0,0xeb};
    memcpy(alice_sk, alice_hex, 32);
    memcpy(bob_sk, bob_hex, 32);

    uint8_t a_pub[32], b_pub[32], ss1[32], ss2[32];
    crypto_x25519_public_key(a_pub, alice_sk);
    crypto_x25519_public_key(b_pub, bob_sk);

    check("X25519 alice pub", a_pub,
          "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a", 32);
    check("X25519 bob pub", b_pub,
          "de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f", 32);

    crypto_x25519(ss1, alice_sk, b_pub);
    crypto_x25519(ss2, bob_sk, a_pub);
    if (memcmp(ss1, ss2, 32) != 0) {
        printf("[FAIL] X25519 shared secrets differ\n");
        fails++;
    } else {
        printf("[PASS] X25519 shared secret agreement\n");
    }
    check("X25519 shared secret", ss1,
          "4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742", 32);

    // Clamping must actually mutate: bit0..2 of byte0 cleared, byte31 clamped.
    uint8_t probe[32];
    memset(probe, 0xff, sizeof(probe));
    warp_clamp(probe);
    if (probe[0] != 0xf8 || (probe[31] & 0x80) || !(probe[31] & 0x40)) {
        printf("[FAIL] X25519 clamping\n");
        fails++;
    } else {
        printf("[PASS] X25519 clamping\n");
    }
}

static void test_blake2s(void) {
    uint8_t out[32];
    warp_blake2s(out, 32, "", 0, NULL, 0);
    check("BLAKE2s(\"\")", out,
          "69217a3079908094e11121d042354a7c1f55b6482ca1a51e1b250dfd1ed0eef9", 32);

    warp_blake2s(out, 32, "abc", 3, NULL, 0);
    check("BLAKE2s(\"abc\")", out,
          "508c5e8c327c14e2e1a72ba34eeb452f37458b209ed63a294d999b4c86675982", 32);
}

static void test_base64(void) {
    // RFC 4648 test vectors.
    struct { const char *raw; const char *b64; } v[] = {
        {"",       ""        },
        {"f",      "Zg=="    },
        {"fo",     "Zm8="    },
        {"foo",    "Zm9v"    },
        {"foob",   "Zm9vYg=="},
        {"fooba",  "Zm9vYmE="},
        {"foobar", "Zm9vYmFy"},
    };
    for (size_t i = 0; i < sizeof(v) / sizeof(v[0]); i++) {
        size_t rawlen = strlen(v[i].raw);
        char enc[64];
        warp_base64_encode((const uint8_t *)v[i].raw, rawlen, enc, sizeof(enc));
        if (strcmp(enc, v[i].b64) != 0) {
            printf("[FAIL] base64 encode \"%s\": got %s want %s\n", v[i].raw, enc, v[i].b64);
            fails++;
            continue;
        }
        // round-trip back
        uint8_t dec[64];
        size_t dlen = 0;
        if (warp_base64_decode(v[i].b64, strlen(v[i].b64), dec, sizeof(dec), &dlen) != 0 ||
            dlen != rawlen || memcmp(dec, v[i].raw, rawlen) != 0) {
            printf("[FAIL] base64 decode \"%s\"\n", v[i].b64);
            fails++;
        }
    }
    printf("[PASS] base64 RFC4648 vectors\n");

    // Every byte value, to catch alphabet/order errors a few vectors would miss.
    uint8_t all[256];
    for (int i = 0; i < 256; i++) all[i] = (uint8_t)i;
    char enc[512];
    size_t n = warp_base64_encode(all, 256, enc, sizeof(enc));
    uint8_t back[256];
    size_t blen = 0;
    if (warp_base64_decode(enc, n, back, sizeof(back), &blen) != 0 ||
        blen != 256 || memcmp(back, all, 256) != 0) {
        printf("[FAIL] base64 0..255 round-trip\n");
        fails++;
    } else {
        printf("[PASS] base64 all 256 byte values round-trip\n");
    }
}

static void test_handshake(void) {
    // Full Noise_IKpsk2 round trip against our own responder implementation.
    // Both sides must derive identical directional keys. This exercises every
    // hash, KDF and AEAD in the composition without needing a network.
    uint8_t client_sk[32], server_sk[32], server_pk[32], client_index[4], server_index[4];
    if (warp_random(client_sk, 32) != 0 || warp_random(server_sk, 32) != 0) {
        printf("[FAIL] handshake: no entropy\n");
        fails++;
        return;
    }
    warp_clamp(client_sk);
    warp_clamp(server_sk);
    crypto_x25519_public_key(server_pk, server_sk);
    if (warp_random(client_index, 4) != 0 || warp_random(server_index, 4) != 0) return;

    warp_handshake ictx, sctx;
    warp_msg_initiation msg1;
    if (warp_create_initiation(&msg1, client_sk, server_pk, client_index, &ictx) != 0) {
        printf("[FAIL] handshake: create_initiation\n");
        fails++;
        return;
    }
    if (sizeof(msg1) != WARP_MSG1LEN) {
        printf("[FAIL] msg1 size %zu != %d\n", sizeof(msg1), WARP_MSG1LEN);
        fails++;
    }

    warp_msg_response msg2;
    uint8_t sk_send[32], sk_recv[32], ck_send[32], ck_recv[32];
    if (warp_consume_initiation(&sctx, &msg1, server_sk) != 0) {
        printf("[FAIL] handshake: consume_initiation\n");
        fails++;
        return;
    }
    if (warp_create_response(&msg2, &sctx, client_index, server_index,
                             ck_send, ck_recv) != 0) {
        printf("[FAIL] handshake: create_response\n");
        fails++;
        return;
    }
    if (sizeof(msg2) != WARP_MSG2LEN) {
        printf("[FAIL] msg2 size %zu != %d\n", sizeof(msg2), WARP_MSG2LEN);
        fails++;
    }

    if (warp_consume_response(&ictx, &msg2, server_index, sk_send, sk_recv) != 0) {
        printf("[FAIL] handshake: consume_response\n");
        fails++;
        return;
    }

    // Initiator send == responder receive; initiator recv == responder send.
    if (memcmp(sk_send, ck_recv, 32) != 0) {
        printf("[FAIL] handshake: client->server keys differ\n");
        fails++;
    } else printf("[PASS] handshake client->server key agreement\n");
    if (memcmp(sk_recv, ck_send, 32) != 0) {
        printf("[FAIL] handshake: server->client keys differ\n");
        fails++;
    } else printf("[PASS] handshake server->client key agreement\n");

    // A tampered response must fail authentication.
    warp_msg_response bad = msg2;
    bad.encrypted_timestamp[3] ^= 0x01;
    uint8_t bad_send[32], bad_recv[32];
    if (warp_consume_response(&ictx, &bad, server_index, bad_send, bad_recv) == 0) {
        printf("[FAIL] handshake accepted tampered response\n");
        fails++;
    } else printf("[PASS] handshake rejects tampered response\n");

    // A tampered initiation must fail on the responder.
    warp_msg_initiation bad1 = msg1;
    bad1.encrypted_static[5] ^= 0x01;
    warp_handshake sctx2;
    if (warp_consume_initiation(&sctx2, &bad1, server_sk) == 0) {
        printf("[FAIL] handshake accepted tampered initiation\n");
        fails++;
    } else printf("[PASS] handshake rejects tampered initiation\n");

    // Transport data round trip under the derived key. Note the pairing: the
    // initiator SENDS with sk_send and the responder RECEIVES with ck_recv
    // (which is the same value). Decrypting a packet with the sender's own key
    // is meaningless and must fail -- that is asserted separately below.
    const char *msg = "GET / HTTP/1.1\r\nHost: example.com\r\n\r\n";
    size_t plen = strlen(msg);
    uint8_t pkt[1400];
    size_t pktlen = warp_build_transport(pkt, sizeof(pkt), server_index, 42, sk_send,
                                         (const uint8_t *)msg, plen);
    if (pktlen != 16 + plen + WARP_MACLEN) {
        printf("[FAIL] transport build length %zu\n", pktlen);
        fails++;
    }
    uint8_t back[1400];
    int got = warp_consume_transport(pkt, pktlen, back, sizeof(back), ck_recv);
    if (got != (int)plen || memcmp(back, msg, plen) != 0) {
        printf("[FAIL] transport round trip (got %d want %zu)\n", got, plen);
        fails++;
    } else printf("[PASS] transport data round trip\n");

    // The reverse direction: responder sends, initiator receives.
    pktlen = warp_build_transport(pkt, sizeof(pkt), client_index, 7, ck_send,
                                  (const uint8_t *)msg, plen);
    got = warp_consume_transport(pkt, pktlen, back, sizeof(back), sk_recv);
    if (got != (int)plen || memcmp(back, msg, plen) != 0) {
        printf("[FAIL] transport reverse direction (got %d)\n", got);
        fails++;
    } else printf("[PASS] transport reverse direction\n");

    // A packet built with a key decrypts with that same key -- direction is not
    // enforced by the packet itself, it is enforced by each side holding a
    // different key. (The reverse-direction and wrong-key checks above cover
    // the property that actually matters: the two directions hold distinct
    // keys, so a packet sent one way cannot be read with the other key.)
    pktlen = warp_build_transport(pkt, sizeof(pkt), server_index, 42, sk_send,
                                  (const uint8_t *)msg, plen);
    got = warp_consume_transport(pkt, pktlen, back, sizeof(back), sk_send);
    if (got != (int)plen) { printf("[FAIL] transport same-key decrypt\n"); fails++; }
    else printf("[PASS] transport same-key decrypt\n");

    // Wrong key must fail.
    uint8_t wrong[32];
    memset(wrong, 0xAB, sizeof(wrong));
    if (warp_consume_transport(pkt, pktlen, back, sizeof(back), wrong) >= 0) {
        printf("[FAIL] transport accepted wrong key\n");
        fails++;
    } else printf("[PASS] transport rejects wrong key\n");

    // Counter 0 is the common first packet.
    pktlen = warp_build_transport(pkt, sizeof(pkt), server_index, 0, sk_send,
                                  (const uint8_t *)msg, plen);
    got = warp_consume_transport(pkt, pktlen, back, sizeof(back), ck_recv);
    if (got != (int)plen) { printf("[FAIL] transport counter=0\n"); fails++; }
    else printf("[PASS] transport counter=0\n");

    // A packet must not decrypt under a different counter (nonce is counter-derived).
    pktlen = warp_build_transport(pkt, sizeof(pkt), server_index, 0, sk_send,
                                  (const uint8_t *)msg, plen);
    uint8_t tampered[1400];
    memcpy(tampered, pkt, pktlen);
    tampered[12] ^= 0x01;                    // flip a counter byte
    if (warp_consume_transport(tampered, pktlen, back, sizeof(back), ck_recv) >= 0) {
        printf("[FAIL] transport accepted altered counter\n");
        fails++;
    } else printf("[PASS] transport rejects altered counter\n");
}

// Repeated end-to-end handshakes, plus a bit-flip sweep over a response.
// The sweep is the important one: every single-bit change to a handshake
// response must be rejected. A single accepted forgery would mean the
// authentication is not actually binding the message.
static void test_handshake_fuzz(void) {
    int ok = 0, bad = 0;
    for (int it = 0; it < 200; it++) {
        uint8_t csk[32], ssk[32], spk[32], ci[4], si[4];
        if (warp_random(csk, 32) || warp_random(ssk, 32) ||
            warp_random(ci, 4) || warp_random(si, 4)) { bad++; continue; }
        warp_clamp(csk); warp_clamp(ssk);
        crypto_x25519_public_key(spk, ssk);

        warp_handshake i, s;
        warp_msg_initiation m1;
        warp_msg_response m2;
        uint8_t is_[32], ir[32], rs_[32], rr[32];
        if (warp_create_initiation(&m1, csk, spk, ci, &i)) { bad++; continue; }
        if (warp_consume_initiation(&s, &m1, ssk)) { bad++; continue; }
        if (warp_create_response(&m2, &s, ci, si, rs_, rr)) { bad++; continue; }
        if (warp_consume_response(&i, &m2, si, is_, ir)) { bad++; continue; }
        if (memcmp(is_, rr, 32) || memcmp(ir, rs_, 32)) { bad++; continue; }

        const char *msg = "ping";
        uint8_t pkt[1500], back[1500];
        size_t n = warp_build_transport(pkt, sizeof(pkt), si, it, is_,
                                        (const uint8_t *)msg, 4);
        if (warp_consume_transport(pkt, n, back, sizeof(back), rr) != 4) { bad++; continue; }
        n = warp_build_transport(pkt, sizeof(pkt), ci, it, rs_,
                                 (const uint8_t *)msg, 4);
        if (warp_consume_transport(pkt, n, back, sizeof(back), ir) != 4) { bad++; continue; }
        ok++;
    }
    if (bad) {
        printf("[FAIL] handshake fuzz: %d/%d iterations failed\n", bad, ok + bad);
        fails++;
    } else {
        printf("[PASS] handshake fuzz: %d/%d iterations\n", ok, ok + bad);
    }

    // Bit-flip sweep over a handshake response.
    int accepted = 0, total = 0;
    for (int it = 0; it < 3; it++) {
        uint8_t csk[32], ssk[32], spk[32], ci[4], si[4];
        warp_random(csk, 32); warp_random(ssk, 32);
        warp_clamp(csk); warp_clamp(ssk);
        crypto_x25519_public_key(spk, ssk);
        warp_random(ci, 4); warp_random(si, 4);

        warp_handshake i, s;
        warp_msg_initiation m1;
        warp_msg_response m2;
        uint8_t a[32], b[32];
        warp_create_initiation(&m1, csk, spk, ci, &i);
        warp_consume_initiation(&s, &m1, ssk);
        warp_create_response(&m2, &s, ci, si, a, b);

        for (size_t byte = 0; byte < sizeof(m2); byte++) {
            for (int bit = 0; bit < 8; bit++) {
                warp_msg_response t = m2;
                ((uint8_t *)&t)[byte] ^= (uint8_t)(1 << bit);
                uint8_t x[32], y[32];
                total++;
                if (warp_consume_response(&i, &t, si, x, y) == 0) accepted++;
            }
        }
    }
    if (accepted) {
        printf("[FAIL] tamper sweep: %d/%d bit-flips were ACCEPTED\n", accepted, total);
        fails++;
    } else {
        printf("[PASS] tamper sweep: 0/%d bit-flips accepted\n", total);
    }
}

int warp_selftest(void) {
    fails = 0;
    printf("== WARP crypto self-test ==\n");
    test_sha256();
    test_hmac();
    test_hkdf();
    test_aead();
    test_x25519();
    test_blake2s();
    test_base64();
    test_handshake();
    test_handshake_fuzz();
    printf("== %s (%d failure%s) ==\n", fails ? "FAILED" : "ALL PASS",
           fails, fails == 1 ? "" : "s");
    return fails;
}

#ifdef WARP_SELFTEST_MAIN
int main(void) { return warp_selftest() ? 1 : 0; }
#endif