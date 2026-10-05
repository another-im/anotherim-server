%%% Per-device payload encryption for mod_another_push.
%%% Envelope v1: version(1) || ephemeral X25519 public key(32) || nonce(12)
%%%              || AES-256-GCM tag(16) || ciphertext.
-module(mod_another_push_crypto).

-export([seal/2]).

-define(VERSION, 1).
-define(AAD, <<"anotherim-fpush-encrypted-v1">>).

-spec seal(binary(), binary()) -> binary().
seal(RecipientPublicKey, Plaintext) when byte_size(RecipientPublicKey) =:= 32 ->
    {EphemeralPublicKey, EphemeralPrivateKey} = crypto:generate_key(ecdh, x25519),
    SharedSecret = crypto:compute_key(ecdh, RecipientPublicKey,
				      EphemeralPrivateKey, x25519),
    Key = hkdf_sha256(SharedSecret, ?AAD, 32),
    Nonce = crypto:strong_rand_bytes(12),
    {Ciphertext, Tag} = crypto:crypto_one_time_aead(aes_256_gcm, Key, Nonce,
						     Plaintext, ?AAD, true),
    <<?VERSION, EphemeralPublicKey/binary, Nonce/binary, Tag/binary, Ciphertext/binary>>.

-spec hkdf_sha256(binary(), binary(), pos_integer()) -> binary().
hkdf_sha256(InputKeyMaterial, Info, Length) ->
    Salt = <<0:256>>,
    Prk = crypto:mac(hmac, sha256, Salt, InputKeyMaterial),
    Okm = crypto:mac(hmac, sha256, Prk, <<Info/binary, 1>>),
    binary:part(Okm, 0, Length).
