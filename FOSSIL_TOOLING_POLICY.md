# NOZUKO Fossil Tooling Policy

**Status:** Canonical V4.0.1 hotfix published; first successful live enrollment still requires Windows PowerShell testing  
**Canonical script:** `NEZUKO_FOSSIL_SAFE_V4.ps1` (source revision 4.0.1)  
**Ledger:** `Nezuko_Fossils.json`  
**Decision owner:** SAMROCK002

## Mandatory operating rule

For new fossil operations, use only `NEZUKO_FOSSIL_SAFE_V4.ps1`.

The following V3 scripts are retained unchanged as historical references and must not be run against the live ledger or archive:

- `Nezuko_v5-en.ps1`
- `Nezuko_v5.ps1`

They are not compatible with the V4 ledger extension. Their save routine serializes the legacy `files` and `pair_ciphers` maps only; running one after V4 metadata has been added can discard the `v4` section. Do not use their setup, reset, auto-fossilize, manual-add, drive-replacement, or save functions on the live archive.

Do not rename, delete, or overwrite the V3 files. They remain reference material for reviewing legacy behavior.

## What V4.0.1 does

V4.0.1 fixes the first-enrollment failure on Windows PowerShell 5.1/.NET Framework: `File.Replace` is now passed a valid, unique replacement-backup path instead of `$null`. It retains the independently verified `.bak` copy, verifies the backup created by the atomic replacement, and keeps the existing rollback/read-back checks. This is a ledger-commit fix only; it does not alter the Shamir share format, V4 key, legacy records, or file signatures.

**Patched source SHA-256:** `bfd330f10cabe0f7761f8eda31fb5248c7c427f3eb50db675a828a5e6a68d397`

## What V4 does

- Manual file selection only. It does not scan folders automatically.
- Initial V4 enrollment creates a new random 256-bit archive verification key and divides it into five shares using a 2-of-5 Shamir scheme.
- Initial enrollment requires all five separate physical drives connected once.
- Each drive is identified by a persistent random DriveID marker plus local volume/physical-device identity checks. A Windows drive letter is only a temporary access path and may change.
- After enrollment, adding files or verifying V4 records requires any two valid registered V4 drives. The key is reconstructed in memory and authenticated against the V4 key-check value.
- The script tests all ten possible share pairs both before writing shares and again by reading the five stored shares back from the drives.
- Replacing one missing drive requires the four surviving registered drives plus the replacement drive. V4 creates a new share set for the same master key, switches the ledger only after the new shares have been written and checked, then removes the retired share-set files from the four surviving drives. If cleanup fails, the script reports that old-share revocation is incomplete.
- Files are copied byte-for-byte to `FOSSILS/V4/<record-id>/<original-filename>`. Original filenames and extensions are preserved.
- Each new record receives a GUID record ID, SHA-256 digest, HMAC-SHA256 signature, size, timestamp, vault ID, and archive path.
- Exact duplicate content is rejected. An existing filename does not cause an older fossil to be overwritten because every V4 file is stored in its own GUID directory.
- The script creates a byte-for-byte ledger backup before each ledger update, writes a temporary JSON candidate, validates the old maps, and uses a same-volume atomic replace. It has no direct-overwrite fallback.

## How V4 preserves the old ledger

V4 does **not** rebuild or re-sign old fossils.

The original top-level `files` map and `pair_ciphers` map remain logically unchanged. New records are appended under the separate top-level `v4.files` object inside the same `Nezuko_Fossils.json` file. New record IDs are GUIDs; old file names, hashes, signatures, and record keys are not renumbered.

The JSON file's bytes and Git blob hash will change when the V4 section is appended. The script preserves a timestamped byte-for-byte local backup before each update. Existing historical copies of the old JSON remain valid as earlier snapshots; do not compare the new JSON file's overall hash to the old file hash as though they were the same version.

Legacy V3 records continue to use their original V3 signatures and key material. The menu item **Verify legacy V3 files** reads those records without rewriting them.

## Key and encryption boundaries

- V4 shares are stored locally on the five drives under `NOZUKO_V4/sets/<set-id>/share.json`.
- Never upload `NOZUKO_V4` folders, share files, `nzk_keys.bin`, `nzk_drives.json`, recovery material, or master-key material to GitHub or a cloud repository.
- The V4 shares are not stored in `Nezuko_Fossils.json`; that file contains public-style metadata and HMAC records only.
- The archive files themselves are **not encrypted by this script**. As in V3, the original file bytes are copied unchanged. The two-drive reconstructed key is used for HMAC integrity/authenticity checks, not for encrypting file contents.
- SHA-256 detects byte changes when compared with a trusted recorded digest. HMAC-SHA256 authenticates the digest using the reconstructed archive key. Neither operation encrypts the file.
- V3's pair-key copies were duplicated across two drives; the old V3 implementation did not implement a cryptographically sound 2-of-5 threshold. V4 uses a separate new key and share set for new records. It does not retrofit the legacy V3 key or old signatures.

## First-time setup and replacement rules

1. Back up the complete archive and `Nezuko_Fossils.json` independently before initial enrollment.
2. Confirm the five selected volumes are five separate physical disks. The script rejects two partitions mapped to the same physical disk.
3. Run V4 once with all five disks connected and choose **Initialize V4**. It creates new V4 share folders; it does not modify V3 key files or the V3 drive registry.
4. After successful enrollment, any two of the five V4 drives can support manual additions and V4 verification.
5. Keep the five drives physically separate. Loss of three or more shares can make the V4 key unrecoverable.
6. To replace one missing drive safely, connect all four surviving registered drives and one new, separately identified physical drive. Do not attempt a partial re-share.
7. Do not initialize V4 again after enrollment. Reinitialization is blocked by design.

## Runtime and verification status

- Target runtime: Windows PowerShell 5.1.
- The script depends on Windows WMI volume-to-physical-disk associations and the Windows Forms file picker (with a manual-path fallback).
- The Shamir arithmetic was checked independently with 100 random 32-byte secrets across all ten possible pairs. The script also runs all-ten-pairs self-tests during enrollment and verifies the stored shares after writing.
- **No live PowerShell execution or test against SAMROCK002's actual drives has been performed by the publishing assistant.** Treat the source as statically reviewed and do not claim production testing until the architect runs it on the intended Windows machine and records the results.
- The configured local root and legacy registry paths are inherited from the supplied V3 installation. If the archive has moved, edit the path constants at the top of the script before running; never guess a replacement path.

## Update policy

Any future update must start from the current V4 source and preserve:

- the legacy top-level `files` and `pair_ciphers` data;
- the V4 vault ID and current key-check value;
- current share-set and DriveID semantics;
- every existing V4 record and signature;
- timestamped byte-for-byte ledger backups and atomic replacement;
- the manual-only addition policy.

A future key scheme or file-content-encryption feature must be introduced as a separately versioned design with a tested recovery path. It must not silently reinterpret V3 records or replace V4 keys.

**Canonical rule:** Until SAMROCK002 explicitly designates a later tested release, `NEZUKO_FOSSIL_SAFE_V4.ps1` is the only approved script for manual fossil additions and V4 drive management.