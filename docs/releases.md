# Releases: versions, built bitstreams, and where the images live (proposal)

**Status: a proposal for review. Nothing in it is implemented; the workflow files below are sketches that were not run.** Statements that were not checked here are marked *(to verify)*.

The aim: a tag `vX.Y.Z` of this repository produces a GitHub **Release** with the bitstreams of the boards that were built from exactly that tag, with a manifest that says what
each one is (target, commit, tool version, timing), and the pull requests are checked by the tests that need no vendor tool. RT-11 disk images and the owner's SD card data stay out of it.

## 1. What there is today

| Fact | State |
|------|-------|
| CI | none (no `.github/`) |
| Tags and versions | no tag; every core is `0.1.0` (`yshestakov:boards:qa7:0.1.0`, ...) |
| Commit messages | Conventional Commits already (`feat(de0): ...`, `fix`, `docs`, `test`), one topic per commit, squash-merged pull requests |
| Dependencies | `fusesoc.conf` pins four libraries by **branch name**, not commit: `cpu11` `master`, `mem_ctrl` / `sdram_controller` / `sdspi` `fusesoc` (the comment there says "pin once a release is tagged") |
| Builds | Vivado 2023.2, Quartus 13.0sp1 in a container (`q13.sh`), the Gowin IDE: all on one host (`samar`); 10 to 20 minutes a target; **never two Vivado builds at once** |
| Tests without hardware | Icarus testbenches (`fusesoc ... --target=sim`), 48 Python tests, the SIMH tests (`tools/simh/*.sh`, need RT-11 and a SIMH build) |
| Tests with hardware | `tools/board_rt11_test.py`, the link and debug tests: they **load the owner's boards**, so they need an explicit request (AGENTS.md) |
| Bitstreams | kept by hand in a scratch folder after a cleanup; the repository ignores `build/` and bitstreams |

## 2. What goes into a release, and what does not

| Item | In a public release? | Why |
|------|----------------------|-----|
| Bitstreams (`.bit`, `.sof`, `.fs`) of the blessed targets, 0.5 to 2 MB each | **yes** | the product of the repository |
| Manifest (`manifest.json`), `SHA256SUMS`, the build reports' key numbers | **yes** | what each file is; the timing gate |
| Boot tapes (`lib/soc/tst/*.lda`), the host tools, the docs, the source | yes (the source tarball of the tag) | ours, MIT |
| `SD.MAC`, `SDSCAN.MAC`, the test programs (source) | yes (in the source tarball) | ours, MIT |
| `SD.SYS`, `SDX.SYS`, `SDSCAN.SAV` (built) | **not until reviewed** | they are built by the DEC MACRO-11 and `SYSMAC.SML` inside RT-11; the output contains code that macros of DEC expand: whether that may be redistributed is unclear |
| **RT-11 disk images** (`SYS.DSK`, the XM volume) and RT-11 files | **never** | DEC / HP software, redistribution terms unclear; the user builds a volume from their own distribution with `make_card.py` and the tools |
| SD card images, dumps, backups, `RT11SDIO.INI` of a real card | **never** | the owner's data |

## 3. Where things live

| Kind | Place | Reason |
|------|-------|--------|
| Released bitstreams | **GitHub Releases** (by tag) | permanent, addressable by URL, up to 2 GB an asset; the right place for versioned binaries |
| Bitstreams and logs of pull requests | Actions artifacts | 90 days (the default), login needed: fine for something to look at, not for a release |
| The lab: build cache, the images of the boards, card backups | **NFS or SMB on the LAN** | fast, cheap, the same tree for every board host ([remote-boards.md](remote-boards.md)); backed up like any data |
| Private card images, `qa7bak`-style backups | a private store (NFS with a backup, or `rclone` to a cloud drive) | only by the owner's decision: they hold personal data |
| Large private images if a remote team needs them | a private repository's releases, or an OCI registry (`ghcr.io`) | same tooling, access control |

Not recommended: **git** or **Git LFS** for binaries (they stay in history forever and LFS has quotas); a cloud drive as the source of truth of a build (no stable URL, no checksum discipline).

## 4. Versions: the tag is the version

`release-please` *(to verify the configuration against the current action)* reads the Conventional Commits since the last tag, opens a **release pull request** that updates `CHANGELOG.md` and the version, and
when it is merged creates the tag `vX.Y.Z` and the GitHub Release (empty of assets at that moment). The commits of this repository already have the shape it needs.

What the numbers mean for a hardware and software repository:

| Bump | When |
|------|------|
| MAJOR | a change that breaks software or a board set-up: a register map or a bus address, a renamed or removed blessed target, a link protocol change (`wb_uart_mux` frames, `wb_sdsrv` frames) |
| MINOR | a new blessed target, a new tool, a new option of an existing one |
| PATCH | a fix, a timing fix without interface change, documentation |

The version of a bitstream: the **file name** (`qa7-f11_ddr3_sd_rom_cp_2m-v0.4.0.bit`) and the manifest. Putting it into the design (a version register, or the `ID` reply of the card server) would let a loaded
board report it; that needs an RTL change and a decision where it is read (`wb_panel` statistics, `wb_sdsrv` `ID`, a CPU register): **phase 2, not needed for the first release**. The `0.1.0` of the cores
is not the release version; it stays or is bumped by the release pull request as `extra-files` *(to decide)*.

## 5. The pipeline

```mermaid
flowchart LR
    PR["pull request"] --> CI["ci.yml (GitHub runner): Icarus sim, Python tests, SIMH tests"]
    M["merge to main"] --> RP["release-please: the release pull request (CHANGELOG, version)"]
    RP -- "merged" --> TAG["tag vX.Y.Z + Release"]
    TAG --> B["release-build.yml (self-hosted runner): releases.yml -> fusesoc + Vivado / Quartus / Gowin, one build at a time"]
    B --> G{"timing met?"}
    G -- "yes" --> U["gh release upload: bitstreams, manifest.json, SHA256SUMS"]
    G -- "no" --> H["the target is left out and named in the release notes"]
```

**`ci.yml`** on GitHub-hosted runners, every pull request and push: `fusesoc` sims of `wb_sdio`, `wb_sdsrv`, `wb_uart_mux`, ... (Icarus from the distribution), `python -m unittest tools/test_*.py` (needs `exfatprogs`),
the lint targets. The SIMH tests need a SIMH build (cached by the commit of the fork) and an RT-11 base disk: **the disk cannot be in CI** (section 2), so they stay a local or self-hosted job.

**`release-build.yml`** on a **self-hosted runner** (label `fpga-build`) when a tag `v*` is pushed or by `workflow_dispatch`: vendor tools cannot be installed on hosted runners and their installers must not be
redistributed. Rules for the job: `permissions: contents: write` only here, `concurrency: {group: fpga-build, cancel-in-progress: false}` (one build at a time), never on `pull_request` from forks (a self-hosted runner
runs whatever the workflow file says), a timeout per target.

`tools/release_build.py` (new): reads `releases.yml`, builds each target in a scratch directory, parses the timing and utilisation reports, copies the bitstream, writes the manifest, and exits non-zero on a timing miss
unless the entry has `allow_timing_miss: <reason>` (the vm3 2 MB build on the QA7 misses setup by 0.054 ns: it would be listed as a miss, not silently shipped).

```yaml
# releases.yml (sketch): the blessed targets, per board
qa7:
  - {target: vm2_ddr3_sd4_srv,            use: "card server (sdsrv.py, 512 byte link FIFO)"}
  - {target: f11_ddr3_sd_rom_cp_2m,       use: "f11, 2 MB, RT-11FB / XM, SD.SYS with SDCPY"}
  - {target: vm3_ddr3_sd_rom_cp_cc85x_2m, use: "vm3 85 MHz, 2 MB", allow_timing_miss: "setup -0.054 ns"}
de0:
  - {target: vm2_sdram_sd_srv,            use: "card server"}
  - {target: f11_sdram_sd_rom_cp_25,      use: "f11, 2 MB, SD at 25 MHz (sample shift 3)"}
nano9k:  [...]   # the Gowin targets of gen_targets.py
```

```json
// manifest.json (sketch), one entry per file
{"file": "de0-f11_sdram_sd_rom_cp_25-v0.4.0.sof", "board": "de0", "target": "f11_sdram_sd_rom_cp_25", "commit": "<sha>",
 "tool": "Quartus II 13.0sp1", "setup_ns": 2.25, "hold_ns": 0.278, "logic_elements": 9956, "sha256": "<...>",
 "deps": {"cpu11": "<sha>", "sdspi": "<sha>", "mem_ctrl": "<sha>", "sdram_controller": "<sha>"}}
```

```yaml
# .github/workflows/release-build.yml (sketch, not run)
on: {push: {tags: ["v*"]}, workflow_dispatch: {}}
concurrency: {group: fpga-build, cancel-in-progress: false}
jobs:
  build:
    runs-on: [self-hosted, fpga-build]
    timeout-minutes: 720
    permissions: {contents: write}
    steps:
      - uses: actions/checkout@v4
      - run: tools/release_build.py --config releases.yml --out dist --tag "$GITHUB_REF_NAME"
      - run: gh release upload "$GITHUB_REF_NAME" dist/* --clobber
        env: {GH_TOKEN: "${{ github.token }}"}
```

## 6. What has to be fixed before the first tag

1. **Pin the dependencies by commit.** `fusesoc.conf` names branches (`master`, `fusesoc`): a tag must rebuild the same design a year later. A `deps.lock` (the four commit hashes) written by the release build and checked by it, or `sync-version` set to the hashes at tag time. The manifest records them.
2. **Licences.** The repository is MIT (`LICENSE`); some files keep their own notices (README "License"). A bitstream that contains the **ZipCPU SDIO controller (`deps/sdspi`, GPL-3.0 per [sdcard.md](sdcard.md))** conveys GPL code:
   the release must offer the Corresponding Source, i.e. the tag **and the pinned `deps` commits** (a source bundle of all five as a release asset), and say so in a `NOTICE` file. `cpu11` has a `license.md`, `mem_ctrl` and `sdspi` showed no licence file in the checkout
   *(to verify each)*. Vendor IP in a bitstream (the Xilinx MIG, PLL wizard output, the Gowin and Altera megafunctions) has its own terms *(to verify that redistribution of the generated bitstreams is allowed for the free editions)*.
3. **Reproducibility.** Vivado and Quartus put a date in the bitstream header: the same source may give a different SHA-256 *(to verify per tool)*. So the promise is "same source, same tool, same timing numbers", not byte identity; the manifest carries the checksum of the file that was released.
4. **Provenance.** GitHub artifact attestations (`actions/attest-build-provenance`) *(to verify availability for this repository)*, or a signed `SHA256SUMS` (minisign or cosign), so that a downloaded file can be tied to the runner and the tag.

## 7. Boards in the loop (optional, manual)

A release candidate can be tested on the real boards by `tools/board_rt11_test.py` and the link tests through a **manual** workflow (`workflow_dispatch`) on the same runner, in a GitHub **environment with required reviewers**. The reviewer's
approval is the explicit request that AGENTS.md demands before a board is loaded; CI never programs a board on its own. The boards and their cards are the owner's: the suite writes only the scratch unit. Boards on other hosts: [remote-boards.md](remote-boards.md).

## 8. Phases

| Phase | Work | Accepted when |
|-------|------|---------------|
| 0 | `ci.yml` on hosted runners (the sims, the Python tests); `deps.lock`; `NOTICE` and the licence review of section 6 | a pull request shows green checks; a rebuild from a clean checkout uses the same dependency commits |
| 1 | `release-please` (config, the first release pull request, `CHANGELOG.md`), the policy of section 4 in `CONTRIBUTING` or `docs/` | merging the release pull request creates `v0.x.0` and a Release without assets |
| 2 | `releases.yml`, `tools/release_build.py`, the self-hosted runner (restricted to tags and dispatch), the manifest and `SHA256SUMS` | the tag builds the blessed targets one by one, the Release lists them with their timing |
| 3 | the version into the design, the attestation, the manual board workflow with an approval | a loaded board reports its tag; a file can be verified against the Release |
| 4 | the NFS or SMB layout of the lab and a backup | the images and card backups are in one place outside the scratch directory |

## 9. Open questions for the review

1. Is the repository public (the Release assets and the GPL obligation), and is a self-hosted runner on the build host acceptable (a restricted one: tags and dispatch only)?
2. Which targets are blessed per board, and may a timing miss ever be released (as "experimental")?
3. May built `SD.SYS` / `SDX.SYS` be released, or only the source (section 2)? A legal question, not a technical one.
4. One version for the whole repository, or one per board (a board set-up changes at a different pace from the library)? The proposal is one, with the manifest saying which boards changed.
5. Where should the lab store live (NFS or SMB), and who backs it up?

## 10. Summary

| Question | Answer |
|----------|--------|
| Releases | GitHub Releases by tag, with bitstreams, `manifest.json`, `SHA256SUMS`; the timing is a gate |
| Versions | `release-please` from the Conventional Commits; MAJOR = a change that breaks software or a board set-up |
| CI | hosted runners for everything without vendor tools (phase 0); builds on a self-hosted runner, tags and dispatch only |
| Storage | Releases for the public files, NFS or SMB for the lab, private stores for card data; **RT-11 images are never published**; no git or LFS binaries |
| Before the first tag | pin the dependencies by commit, settle the GPL and vendor IP terms, decide on `SD.SYS` binaries |
| Not done | everything; the workflow sketches were not run |
