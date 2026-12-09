# Automas API release signing keys

Place the **public** release verification key here as:

```text
keys/automasapi-release-public.asc
```

- Publish only the public key with release packages.
- Never commit private keys, passphrases, or secring files.
- CI/signing hosts keep the private key in protected secrets only.

See `docs/RELEASE.md` for signing and verification procedures.
