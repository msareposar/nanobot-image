# nanobot-image

Container image for the nanobot instance that runs on lenovo-r720.

Source code is not vendored here. The image is built from the upstream release
pinned in `UPSTREAM_REF` (HKUDS/nanobot) using the `Dockerfile` in this
repository, which is upstream's Dockerfile plus local customizations:

- `gh` CLI from the GitHub APT repository (latest at build time)
- `gws` — Google Workspace CLI, npm `@googleworkspace/cli` (musl static binary,
  the npm glibc build needs GLIBC >= 2.39)
- `lark-cli` — npm `@larksuite/cli`, platform binary fetched in postinstall
- `codegraph` — npm `@colbymchenry/codegraph`, self-contained runtime
- `cf` — Cloudflare CLI, npm `cf`
- `aliyun` — Aliyun CLI, official linux tarball from `aliyuncli.alicdn.com`
- `NANOBOT_CHANNELS=discord,weixin,qq,feishu` as the default channel set

The npm tools live in a `cli-tools` build stage and reach the final image in a
single `COPY --from` layer placed before the application sources, so source
changes never invalidate it. apt lists and the npm cache use BuildKit cache
mounts; npm install scripts are opt-in and granted only to the packages that
need them.

## Files

- `Dockerfile` — the image definition actually used for builds
- `.upstream/Dockerfile` — upstream's copy from the last sync, used as the
  three-way merge base so customizations survive
- `UPSTREAM_REF` — upstream release tag that both the Dockerfile and the source
  tree come from
- `.github/workflows/sync-upstream.yml` — daily: bumps `UPSTREAM_REF` to a new
  upstream release and merges its Dockerfile; opens an issue if it conflicts
- `.github/workflows/docker-build.yml` — builds and pushes
  `ghcr.io/msareposar/nanobot-image`

## Syncing a conflict by hand

```sh
# fetch the upstream Dockerfile for the pinned release
curl -fsSL "https://raw.githubusercontent.com/HKUDS/nanobot/$(cat UPSTREAM_REF)/Dockerfile" \
  -o .upstream/Dockerfile.new
# resolve the merge by hand, keeping the local customizations
cp .upstream/Dockerfile.new Dockerfile   # then re-apply the local blocks
mv .upstream/Dockerfile.new .upstream/Dockerfile
```

## Manual run

```sh
python scripts/sync_dockerfile.py   # same script the daily workflow runs
```
