# Physical-device and repository acceptance

This checklist is separate from hosted CI. Never describe a build as physical-device certified merely because the automated gate passed. Use disposable test libraries, a backed-up test phone, and the exact release SHA-256. Do not clear or fill a user's real device storage. Do not collect PINs, biometric images, personal PDFs, or filenames.

| Required manual/device check | Procedure and evidence |
| --- | --- |
| Permanent Android upgrade | Back up a fixture library on the authentic prior permanently signed APK. Record document IDs, folder/category/tag IDs, SHA-256 and counts; install the new same-certificate APK in-place; verify all records and hashes; restore a separate backup on a separate test device. |
| Signed iOS upgrade | On a provisioned iPhone, install the previous and candidate signed IPA in-place with matching bundle identity. Repeat the complete fixture and backup round trip. Unsigned macOS build is not this test. |
| Android fingerprint and device credential | On a secure test phone, enable lock, cancel, intentionally fail once, authenticate, verify immediate/30/60/300-second timeout, background, resume, kill, launch and disable. Verify no locked route is accessible; repeat share/open intent. |
| iOS Face ID / Touch ID / passcode | Repeat above on a provisioned iPhone using system authentication. Test canceled, unavailable, denied biometric permission, device passcode fallback and changed enrollment. |
| Complete cross-platform UI | Import, Grid, Phone, search, share, preview, copy/move/rename, trash/restore, duplicate detection, folders, category/tag/smart collections, reminders, quick access, Home customization, profile notes/links/version/expiry, backup/recovery. Check files and metadata before and after. |
| Physical RAM, heap and low-storage | With an isolated test library and controlled storage quota on a dedicated test device, record retained heap and PSS after repeated navigation, import and backup for 30 minutes. Simulate low storage and low memory using safe OS tools; record rollback and hashes. Never exhaust a personal device's disk. |
| Physical battery/CPU | Same device, brightness, network, dataset and OS state for baseline/candidate. Record 30-minute idle and repeated workflow energy measurements with Android Studio/Perfetto or Xcode Instruments. Repeat three times, report median and variance. Emulator battery counters are not an energy measurement. |
| Native dependency and permission security | Review resolved Android Gradle and CocoaPods dependencies, known CVEs, generated manifest/entitlements and exported components. Investigate changes rather than automatically remove dependencies/permissions. |
| Repository rules and release protection | Repository administrator configures required status check **DocsGrid Quality Gate**, strict up-to-date branch rules, no force pushes/bypass to main/development, protected permanent-signing environment and authorized reviewers. Check actual rules and permissions in repository settings. A workflow file alone cannot enforce GitHub repository protection. |

For every test record candidate SHA, baseline SHA, device/OS, fixture scope, measured values, PASS/FAIL/NOT TESTED, and sanitized evidence. For a failed test, preserve the original data, stop production publication, diagnose and rerun after a fix. Never mark inaccessible hardware or missing evidence as PASS.

Hosted CI can enforce only its own automated checks. Real hardware, iOS signing/provisioning and GitHub administrative rules require separately authorized resources. Their status remains explicitly pending in the quality report until independently verified.
