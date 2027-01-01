#define __STDC_WANT_LIB_EXT1__ 1
#include <string.h>
#include <Security/SecRandom.h>
#include "include/BridgeyKEM.h"

#define MLK_CONFIG_PARAMETER_SET 768
#define MLK_CONFIG_NO_RANDOMIZED_API
#include "mlkem_native.h"

_Static_assert(BridgeyPublicBytes == MLKEM768_PUBLICKEYBYTES &&
               BridgeyPrivateBytes == MLKEM768_SECRETKEYBYTES &&
               BridgeyCiphertextBytes == MLKEM768_CIPHERTEXTBYTES &&
               BridgeySecretBytes == MLKEM_BYTES, "ML-KEM-768 buffer sizes");

void bridgey_clear(void *bytes, size_t count) {
    if (count) (void)memset_s(bytes, count, 0, count);
}

int bridgey_keypair(uint8_t *pk, uint8_t *sk) {
    uint8_t coins[2 * MLKEM_SYMBYTES];
    int status = SecRandomCopyBytes(kSecRandomDefault, sizeof coins, coins);
    if (status == 0) status = PQCP_MLKEM_NATIVE_MLKEM768_keypair_derand(pk, sk, coins);
    bridgey_clear(coins, sizeof coins);
    return status;
}

int bridgey_encapsulate(uint8_t *ct, uint8_t *secret, const uint8_t *pk) {
    uint8_t coins[MLKEM_SYMBYTES];
    int status = SecRandomCopyBytes(kSecRandomDefault, sizeof coins, coins);
    if (status == 0) status = PQCP_MLKEM_NATIVE_MLKEM768_enc_derand(ct, secret, pk, coins);
    bridgey_clear(coins, sizeof coins);
    return status;
}

int bridgey_decapsulate(uint8_t *secret, const uint8_t *ct, const uint8_t *sk) {
    return PQCP_MLKEM_NATIVE_MLKEM768_dec(secret, ct, sk);
}

// Upstream portable single compilation unit. All randomness comes from Security.framework.
#include "mlkem_native.c"
