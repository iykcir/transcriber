const test = require('node:test');
const assert = require('node:assert/strict');
const { createKeyStore } = require('../src/api-key');

// Mirrors main.js: writeConfig merges and serializes to JSON (which drops
// keys whose value is undefined).
function fakeConfig(initial = {}) {
  let json = JSON.stringify(initial);
  return {
    readConfig: () => JSON.parse(json),
    writeConfig: (data) => { json = JSON.stringify({ ...JSON.parse(json), ...data }); },
    raw: () => json,
  };
}

const fakeSafeStorage = (available = true) => ({
  isAsyncEncryptionAvailable: async () => available,
  encryptStringAsync: async (s) => Buffer.from(`enc:${s}`),
  decryptStringAsync: async (b) => ({ result: b.toString().slice(4), shouldReEncrypt: false }),
});

const undecryptable = () => ({ ...fakeSafeStorage(),
  decryptStringAsync: async () => { throw new Error('bad'); } });

test('save trims and stores only the encrypted key', async () => {
  const cfg = fakeConfig({ autoSummarize: true });
  const store = createKeyStore({ ...cfg, safeStorage: fakeSafeStorage() });
  await store.save('  sk-abc\n');
  assert.equal(cfg.readConfig().anthropicKeyEnc, Buffer.from('enc:sk-abc').toString('base64'));
  assert.doesNotMatch(cfg.raw(), /sk-abc/);
  assert.equal(await store.get(), 'sk-abc');
  assert.equal(await store.has(), true);
});

test('save rejects an empty key', async () => {
  const store = createKeyStore({ ...fakeConfig(), safeStorage: fakeSafeStorage() });
  await assert.rejects(store.save('   '), /Enter an API key/);
});

test('save refuses when encryption is unavailable and leaves config unchanged', async () => {
  const cfg = fakeConfig({ model: 'base' });
  const store = createKeyStore({ ...cfg, safeStorage: fakeSafeStorage(false) });
  await assert.rejects(store.save('k'), /Secure storage/);
  assert.deepEqual(cfg.readConfig(), { model: 'base' });
});

test('remove deletes the key and keeps autoSummarize', async () => {
  const cfg = fakeConfig({ autoSummarize: true });
  const store = createKeyStore({ ...cfg, safeStorage: fakeSafeStorage() });
  await store.save('k');
  store.remove();
  assert.equal(await store.has(), false);
  assert.equal(await store.get(), null);
  assert.deepEqual(cfg.readConfig(), { autoSummarize: true });
});

test('get returns null when the stored value cannot be decrypted', async () => {
  const cfg = fakeConfig({ anthropicKeyEnc: 'Zm9v' });
  const store = createKeyStore({ ...cfg, safeStorage: undecryptable() });
  assert.equal(await store.get(), null);
});

test('a key that can no longer be decrypted counts as no key', async () => {
  const cfg = fakeConfig({ anthropicKeyEnc: 'Zm9v' });
  const store = createKeyStore({ ...cfg, safeStorage: undecryptable() });
  assert.equal(await store.has(), false);
});

test('a key the Keychain asks to re-encrypt is stored again under the new key', async () => {
  const cfg = fakeConfig({ anthropicKeyEnc: Buffer.from('old:sk-abc').toString('base64') });
  const store = createKeyStore({ ...cfg, safeStorage: { ...fakeSafeStorage(),
    decryptStringAsync: async (b) => ({ result: b.toString().slice(4), shouldReEncrypt: b.toString().startsWith('old:') }),
  } });
  assert.equal(await store.get(), 'sk-abc');
  assert.equal(cfg.readConfig().anthropicKeyEnc, Buffer.from('enc:sk-abc').toString('base64'));
  assert.equal(await store.get(), 'sk-abc');
});

test('a failed re-encrypt still returns the key and keeps the old copy', async () => {
  const old = Buffer.from('old:sk-abc').toString('base64');
  const cfg = fakeConfig({ anthropicKeyEnc: old });
  const store = createKeyStore({ ...cfg, safeStorage: { ...fakeSafeStorage(),
    encryptStringAsync: async () => { throw new Error('keychain locked'); },
    decryptStringAsync: async () => ({ result: 'sk-abc', shouldReEncrypt: true }),
  } });
  assert.equal(await store.get(), 'sk-abc');
  assert.equal(cfg.readConfig().anthropicKeyEnc, old);
});
