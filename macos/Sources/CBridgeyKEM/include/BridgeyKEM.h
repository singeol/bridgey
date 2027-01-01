#pragma once
#include <stdint.h>
#include <stddef.h>

enum {
    BridgeyPublicBytes = 1184,
    BridgeyPrivateBytes = 2400,
    BridgeyCiphertextBytes = 1088,
    BridgeySecretBytes = 32
};

int bridgey_keypair(uint8_t *pk, uint8_t *sk);
int bridgey_encapsulate(uint8_t *ct, uint8_t *secret, const uint8_t *pk);
int bridgey_decapsulate(uint8_t *secret, const uint8_t *ct, const uint8_t *sk);
void bridgey_clear(void *bytes, size_t count);
