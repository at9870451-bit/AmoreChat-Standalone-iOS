# DeepSeek official v3 ZIP import

## Safety and data policy

- No credentials or remote fetches are used by the parser. ZIP entry names are lookup keys only; extraction destinations are UUIDs in a private temporary directory.
- Preview staging directory: 0700; files: 0600; iOS complete file protection; directory and files excluded from backup.
- Central/local headers, entry bounds, UTF-8/NFC paths, case-folded duplicate paths, ancestor file conflicts, encryption, symlinks/special files, ZIP64 and compression ratios are checked. Payloads, including unreferenced resources and directory members, are decoded with expanded-size and CRC checks before success.
- Manually selected ZIPs have no small archive/file-copy cap. JSON parsing retains the existing 512 MiB per-object resource budget; totals up to 2 GiB; branch/message/text expansion budgets still apply.
- User profile JSON is validated but never persisted. Deterministic namespace/message/session UUID mapping and duplicate-session handling are unchanged.
- Complete original ZIP is NOT copied to ChatArchive. The picker source remains untouched; web-download temporary ZIPs are deleted after parsing. Keep a separate original ZIP backup.

## Rendering and preservation

REQUEST/RESPONSE text and THINK text/durations remain in original fragment order within each channel. Message role, timestamp, thinking flag and completion/failure reason are mapped. Unfinished imports are failed/interrupted, never live streaming. Every raw message is also preserved as a local `application/json` metadata attachment, retaining exact original fragment order, status, flags, tokens, FILE metadata and unknown fields. Session metadata is attached to its first message. This JSON is not an image and is not substituted into response text. Tools, templates and risk notices are preserved, not passed off as normal response text. Unknown fragment types produce an explicit warning plus raw preservation. Missing/invalid required text or malformed FILE arrays fail the archive, not a partial import.

FILE.export_path is an exact, same-session archive-relative lookup. No basename search, arbitrary extraction destination, URL resolution or network download is used. Missing/null paths retain metadata and warn. Unreferenced resource entries are attached visibly to an imported message and warn. If there is no message to own such a resource, the import fails rather than losing it.

All alternative leaves remain separate labeled linear sessions, including the selected current path even when it stops before a leaf. Existing deterministic IDs and namespace are retained. Original title and subsecond timestamp strings also survive in metadata; Date precision and the existing 100-character display-title limit apply to rendered ChatSession.

## Lifecycle contract

`DeepSeekImport.parse(URL)` and `LocalDocumentImport.loadDeepSeek(URL)` return `DeepSeekImportResult` without writing ChatArchive. `result.staging` is a strong owner of the temporary resources.

- Keep the entire result alive while previewing and during commit.
- Cancel/replacement: call `result.staging?.discard()` (idempotent); releasing the final owner also deletes its directory.
- Confirm: `try await archive.commitDeepSeek(result, into: existing)`.
- The actor method filters deterministic duplicates before copying. It copies every message attachment (including metadata), reuses copies of shared ancestor files, rewrites URLs to archive-owned paths and atomically saves the merged snapshot with no suspension between copying and saving.
- Failure removes only files copied by that attempt and preserves existing chats/media. Keep preview alive for retry.
- Publish returned sessions only after success. Then discard preview. Do not merge/save results with raw staging URLs using `result.merging` when attachments exist.
- `DeepSeekWebImportView.onPrepared` signature is unchanged.

## Non-sensitive local diagnostic (2026-11-29)

Only schema/counts and local ZIP CRC verification were performed on the uploaded archive. It was not copied into this repository, tests, a remote server or CI. No source text, titles, IDs, profile values, filenames or image content are in fixtures.

Observed: 111134 ZIP bytes, 13 entries, 9 sessions, 28 messages, 9 leaf paths; 14 USER + 14 ASSISTANT, all FINISHED. Fragment counts: REQUEST 12, RESPONSE 14, THINK 18, FILE 2, CONTENT_RISK 2, TOOL_SEARCH 3, TOOL_OPEN 9 (60 total). One ZIP resource is WebP, 64754 expanded bytes; one other file has null export_path. Previous parser rejected FILE/tool/risk fragments because it accepted only REQUEST/RESPONSE/THINK.

Expected new parser counts: 9 sessions, 28 messages, zero extra branches, 1 original attachment, 1 missing original, 16 preserved non-text fragments, plus 28 message-metadata JSON attachments. This is a schema-derived expectation, NOT a claim that production Swift has run on the private ZIP. This iSH environment has no Swift toolchain; final host compilation is separate.

## Fully synthetic tests

`python3 scripts/make_deepseek_fixture.py /tmp/synthetic-deepseek.zip` never reads a user file. It generates 9 invented sessions, 28 messages, identical public fragment-type counts, 108 invented search result records, one tiny synthetic WebP, an absent non-image file, and a 13-member DEFLATE ZIP. All text/titles/IDs/paths/URLs are invented. Counts are asserted by the generator, which ran locally successfully. Swift expected attachmentCount=1, missingAttachmentCount=1, preservedFragmentCount=16; warnings include preservation and missing-original notices.

XCTest source adds unknown-fragment preservation, raw JSON MIME/content, non-FINISHED status, FILE originals/missing counts, safe staging ownership and explicit discard checks. Existing branches, deterministic replay, copy/atomic commit and malicious ZIP tests remain. No simulator/XCTest/CI was run by this implementation worker.
