-module(cloud_vault_ffi).
-export([encrypt/4, decrypt/5]).

%% AES-256-GCM, the cipher text and the tag that authenticates it and the additional data.
encrypt(Key, Iv, Plain, Aad) ->
    crypto:crypto_one_time_aead(aes_256_gcm, Key, Iv, Plain, Aad, true).

%% The plain text, or an error if the key, cipher text, additional data or tag do not match.
decrypt(Key, Iv, Cipher, Aad, Tag) ->
    case crypto:crypto_one_time_aead(aes_256_gcm, Key, Iv, Cipher, Aad, Tag, false) of
        error -> {error, nil};
        Plain -> {ok, Plain}
    end.
