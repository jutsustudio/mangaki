# App Store metadata

Per-locale App Store metadata in the format of the `asc` CLI (`asc metadata`):

- `app-info/<locale>.json` holds the name (30 characters max) and the subtitle (30 characters max).
- `version/<version>/<locale>.json` holds the keywords (100 characters max). Later it also holds the description and the promotional text.

Check every change before it goes to App Store Connect:

```bash
asc metadata validate --dir metadata
asc metadata plan --app 6770254474 --version 1.0.0 --dir metadata   # dry run, once a store version exists
```

## ASO rules used here

- Keywords are separated by commas with no spaces. No word repeats one already in the name or subtitle, because Apple indexes those fields together.
- No competitor or third-party trademarks, such as other reader apps or Komga (guideline 2.3.7). No "free" claims.
- Some storefronts also index a second locale. For example, the US storefront indexes es-MX as well as en-US, so keywords should not repeat across such pairs.
- Vietnamese uses search terms without diacritics as well, for example `truyentranh`, because people type that way.
- `en-GB` is a second English keyword set. It is used in the UK and other English-speaking storefronts.
