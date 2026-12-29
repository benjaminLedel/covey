-- Sign in with Apple and Google in the app (#1019).
--
-- A pairing that came of such a sign-in is bound to the app that asked for it:
-- the SHA-256 of a secret only that app knows, which it shows on redeeming.
-- Empty: a code somebody carries over by hand, as before.
ALTER TABLE device_pairings ADD COLUMN challenge TEXT NOT NULL DEFAULT '';
-- What Apple wants back when the account is deleted, sealed like a secret.
ALTER TABLE account_signins ADD COLUMN refresh_nonce BYTEA, ADD COLUMN refresh_ciphertext BYTEA;
