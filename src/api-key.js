// The user's Anthropic API key, encrypted with Electron safeStorage (backed
// by the macOS Keychain) and kept in the config as base64. It's only ever
// decrypted in the main process, never sent to the renderer, and never
// written in plain text: if encryption isn't available, saving fails.

/**
 * @param {{
 *   readConfig: () => Record<string, any>,
 *   writeConfig: (data: Record<string, any>) => void,
 *   safeStorage: {
 *     isAsyncEncryptionAvailable: () => Promise<boolean>,
 *     encryptStringAsync: (s: string) => Promise<Buffer>,
 *     decryptStringAsync: (b: Buffer) => Promise<{ result: string, shouldReEncrypt: boolean }>,
 *   },
 * }} deps
 */
function createKeyStore({ readConfig, writeConfig, safeStorage }) {
  /** @param {string} plain */
  async function store(plain) {
    const enc = await safeStorage.encryptStringAsync(plain);
    writeConfig({ anthropicKeyEnc: enc.toString('base64') });
  }

  return {
    /** @param {string} key */
    async save(key) {
      const trimmed = String(key ?? '').trim();
      if (!trimmed) throw new Error('Enter an API key.');
      if (!(await safeStorage.isAsyncEncryptionAvailable())) {
        throw new Error('Secure storage is not available on this Mac.');
      }
      await store(trimmed);
    },

    remove() {
      // writeConfig merges then serializes to JSON, which drops undefined.
      writeConfig({ anthropicKeyEnc: undefined });
    },

    /** @returns {Promise<string | null>} */
    async get() {
      const enc = readConfig().anthropicKeyEnc;
      if (typeof enc !== 'string' || !enc) return null;
      let decrypted;
      try {
        decrypted = await safeStorage.decryptStringAsync(Buffer.from(enc, 'base64'));
      } catch {
        return null;
      }
      const key = decrypted.result || null;
      // The Keychain key was rotated: store the key again under the new one.
      // Failing to do so is harmless, since the old copy still decrypts.
      if (key && decrypted.shouldReEncrypt) {
        try { await store(key); } catch { /* keep the old copy */ }
      }
      return key;
    },

    // A key that can't be decrypted (Keychain reset, new Mac) counts as no
    // key, so Settings offers to add one instead of claiming it's saved.
    async has() {
      return (await this.get()) !== null;
    },
  };
}

module.exports = { createKeyStore };
