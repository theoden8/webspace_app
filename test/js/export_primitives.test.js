// EXPORT-002: the cryptography the app implements itself uses only the
// primitives the requirement names. Rung 5: a primitive is a call into a
// package (cryptography, crypto, encrypt, pointycastle), a cgo call into
// Monocypher, or a platform API, and no Dart type spans the three. Each rule is
// a function over text, so the planted mistakes below run the very function the
// real sources do. What it cannot see is a primitive written out by hand (an
// S-box in a Dart list): that stays the reviewer's.
const test = require('node:test');
const assert = require('node:assert/strict');
const { read, files, dartFiles, code } = require('./helpers/source');

/** The primitives EXPORT-002 names, and the digests it allows outside them. */
const NAMED = new Set(['AES-GCM', 'HMAC-SHA-256', 'HKDF-SHA-256', 'Argon2id', 'X25519', 'Elligator 2']);
const DIGESTS = new Set(['SHA-256', 'SHA3-256']);

const HASH = {
  md5: 'MD5', sha1: 'SHA-1', sha224: 'SHA-224', sha256: 'SHA-256', sha384: 'SHA-384',
  sha512: 'SHA-512', sha512224: 'SHA-512/224', sha512256: 'SHA-512/256',
};
const hashName = (h) => HASH[h.toLowerCase()] ?? h.toUpperCase();

// Each Dart spelling of a primitive in the packages the app can reach, and the
// primitive it is. A spelling that is not here reads as nothing, so the
// families are listed whole, not only the members in use.
const SPELLINGS = [
  [/\b(?:Dart)?AesGcm\b/g, () => 'AES-GCM'],
  [/\bAes(Cbc|Ctr)\b/g, (m) => `AES-${m[1].toUpperCase()}`],
  [/\bAESMode\.(\w+)/g, (m) => `AES-${m[1].toUpperCase()}`],
  [/\bHmac\.(\w+)\(/g, (m) => `HMAC-${hashName(m[1])}`],
  [/\bHmac\(\s*(\w+)/g, (m) => `HMAC-${hashName(m[1])}`],
  [/\bHkdf\(\s*hmac:\s*Hmac\.(\w+)\(/g, (m) => `HKDF-${hashName(m[1])}`],
  [/\bHkdf\((?!\s*hmac:\s*Hmac\.\w+\()/g, () => 'HKDF over a hash it does not name'],
  [/\b(Argon2id|Argon2i|Argon2d|X25519|X448|Ed25519|Ed448|Ecdh\w*|Ecdsa\w*|Rsa\w*|RSA\w*|Chacha20\w*|Xchacha20\w*|Salsa20|Poly1305|Blake2[bs]?\w*|Pbkdf2|Scrypt|Fernet|TripleDes\w*|DESede|RC4\w*)\b/g, (m) => m[1]],
  [/(?<!\bHmac(?:\.|\(\s*))\b(md5|sha1|sha224|sha256|sha384|sha512|sha512224|sha512256)\b/g, (m) => hashName(m[1])],
  [/\bSha(1|224|256|384|512)\(\)/g, (m) => hashName(`sha${m[1]}`)],
  [/\bSHA3Digest\(\s*(\d+)/g, (m) => `SHA3-${m[1]}`],
  [/\b(MD5|SHA1|SHA224|SHA256|SHA384|SHA512|Keccak|Blake2b|RIPEMD160|SM3|Tiger|Whirlpool)Digest\b/g, (m) => m[1]],
];

/** The primitives a Dart source spells, comments left out. */
function dartPrimitives(src) {
  const text = code(src);
  const out = new Set();
  for (const [re, name] of SPELLINGS) for (const m of text.matchAll(re)) out.add(name(m));
  return out;
}

/** The primitives a source uses that EXPORT-002 neither names nor allows as a digest. */
const unnamed = (prims) => [...prims].filter((p) => !NAMED.has(p) && !DIGESTS.has(p) && p !== 'AES-CBC');

/**
 * Where a source uses AES-CBC other than to read an old blob: outside a method
 * named `unsealLegacy…`, or in one that also encrypts.
 */
function cbcWrites(src) {
  const text = code(src);
  const reads = [];
  for (const m of text.matchAll(/\bunsealLegacy\w*\(/g)) {
    let i = m.index + m[0].length - 1;
    for (let depth = 0; ; i++) {
      if (text[i] === '(') depth++;
      else if (text[i] === ')' && --depth === 0) break;
    }
    const open = text.indexOf('{', i);
    let close = open;
    for (let depth = 0; ; close++) {
      if (text[close] === '{') depth++;
      else if (text[close] === '}' && --depth === 0) break;
    }
    reads.push([open, close]);
  }
  const problems = [];
  for (const m of text.matchAll(/\bAESMode\.cbc\b|\bAesCbc\b/g)) {
    if (!reads.some(([a, b]) => m.index > a && m.index < b)) problems.push(`AES-CBC outside a legacy read, at offset ${m.index}`);
  }
  for (const [a, b] of reads) {
    if (/\.encrypt\w*\(/.test(text.slice(a, b))) problems.push('a legacy read that encrypts');
  }
  return problems;
}

// Monocypher's functions, by the primitive each is.
const MONOCYPHER = {
  crypto_x25519: 'X25519',
  crypto_x25519_dirty_fast: 'X25519',
  crypto_x25519_dirty_small: 'X25519',
  crypto_x25519_public_key: 'X25519',
  crypto_elligator_map: 'Elligator 2',
  crypto_elligator_rev: 'Elligator 2',
  crypto_elligator_key_pair: 'Elligator 2',
};

/** The cgo calls into Monocypher a Go source makes that EXPORT-002 does not name. */
function goUnnamed(src) {
  return [...code(src).matchAll(/\bC\.(crypto_\w+)/g)]
    .map((m) => m[1])
    .filter((fn) => !NAMED.has(MONOCYPHER[fn]));
}

/** A platform cryptography API in a native source the app writes. */
const NATIVE_CRYPTO =
  /\bjavax\.crypto\b|\bjava\.security\.(?:MessageDigest|Signature|KeyPairGenerator)\b|\bimport\s+(?:CryptoKit|CommonCrypto)\b|\bCCCrypt\w*|\bSecKey(?:CreateEncryptedData|CreateSignature)\b|\bEVP_\w+|#include\s*<openssl\/|\bgcry_\w+|\bring::|\baes_gcm::|\bchacha20poly1305::/;
const nativeCrypto = (src) => NATIVE_CRYPTO.test(code(src));

const NATIVE_DIRS = [
  ['android/app/src', /\.(kt|java)$/],
  ['ios/Runner', /\.(swift|m|h)$/],
  ['macos/Runner', /\.(swift|m|h)$/],
  ['linux', /\.(cc|c|h)$/],
  ['rust/webspace_adblock/src', /\.rs$/],
];

test('EXPORT-002: Dart cryptography uses only the named primitives, and AES-CBC only reads an old blob', () => {
  const found = [];
  const cbc = [];
  for (const f of dartFiles()) {
    const src = read(f);
    const prims = dartPrimitives(src);
    for (const p of unnamed(prims)) found.push(`${f}: ${p}`);
    if (prims.has('AES-CBC')) cbc.push(...cbcWrites(src).map((p) => `${f}: ${p}`));
  }
  assert.deepEqual(found, [],
    'a primitive EXPORT-002 does not name; use a named one, or amend EXPORT-002 and the export analysis above it first');
  assert.deepEqual(cbc, [], 'AES-CBC may only read a blob sealed before GCM (EXPORT-002)');
});

test('EXPORT-002: the Elligator 2 glue calls Monocypher only for X25519 and Elligator 2', () => {
  const glue = files('go/hiddenkey', /\.go$/).filter((f) => !f.endsWith('_test.go') && !f.includes('/internal/'));
  assert.ok(glue.includes('go/hiddenkey/hiddenkey.go'), 'go/hiddenkey/hiddenkey.go is the glue');
  for (const f of glue) assert.deepEqual(goUnnamed(read(f)), [], f);
});

test('EXPORT-002: no native source the app writes calls a platform cryptography API', () => {
  const found = NATIVE_DIRS
    .flatMap(([dir, re]) => files(dir, re))
    .filter((f) => !f.includes('/build/') && nativeCrypto(read(f)));
  assert.deepEqual(found, [], 'native cryptography is a primitive EXPORT-002 must name and this gate must read');
});

test('EXPORT-002: each rule catches the mistake it is for', () => {
  assert.deepEqual(unnamed(dartPrimitives('final c = Chacha20.poly1305Aead();')), ['Chacha20']);
  assert.deepEqual(unnamed(dartPrimitives('final h = Hmac.sha512();')), ['HMAC-SHA-512']);
  assert.deepEqual(unnamed(dartPrimitives('final k = Hkdf(hmac: Hmac.sha512(), outputLength: 32);')),
    ['HMAC-SHA-512', 'HKDF-SHA-512']);
  assert.deepEqual(unnamed(dartPrimitives('final d = md5.convert(bytes);')), ['MD5']);
  assert.deepEqual(unnamed(dartPrimitives("final d = SHA3Digest(512);")), ['SHA3-512']);
  assert.deepEqual(unnamed(dartPrimitives('final e = Encrypter(AES(key, mode: AESMode.ctr));')), ['AES-CTR']);
  assert.deepEqual(unnamed(dartPrimitives('// Chacha20 in a comment\nfinal h = Hmac.sha256();')), []);
  assert.deepEqual(unnamed(dartPrimitives('final k = Hkdf(hmac: Hmac.sha256(), outputLength: 16);')), []);

  const read = 'String? unsealLegacyCbc(String w) { final c = Encrypter(AES(k, mode: AESMode.cbc)); return c.decrypt(x, iv: iv); }';
  assert.deepEqual(cbcWrites(read), []);
  assert.equal(cbcWrites('String seal(String w) { final c = Encrypter(AES(k, mode: AESMode.cbc)); return c.encrypt(w).base64; }').length, 1);
  assert.deepEqual(cbcWrites('String? unsealLegacyCbc(String w) { final c = Encrypter(AES(k, mode: AESMode.cbc)); c.encrypt(w); return null; }'),
    ['a legacy read that encrypts']);

  assert.deepEqual(goUnnamed('C.crypto_x25519_dirty_fast(a, b); C.crypto_elligator_rev(c, d, e)'), []);
  assert.deepEqual(goUnnamed('C.crypto_aead_lock(a, b, c, d, e, f, g, h)'), ['crypto_aead_lock']);

  assert.ok(nativeCrypto('import javax.crypto.Cipher'));
  assert.ok(nativeCrypto('import CryptoKit'));
  assert.ok(nativeCrypto('EVP_EncryptInit_ex(ctx, cipher, NULL, key, iv);'));
  assert.ok(!nativeCrypto('if (end == std::string::npos) return;'));
});
