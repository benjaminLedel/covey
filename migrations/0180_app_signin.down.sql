ALTER TABLE account_signins DROP COLUMN refresh_ciphertext, DROP COLUMN refresh_nonce;
ALTER TABLE device_pairings DROP COLUMN challenge;
