## MODIFIED Requirements

### Requirement: LICENSE-002 - Copyleft data stays runtime-fetched

Filter lists, blocklists, rules and tiles under GPL/LGPL/CC BY-SA/ODbL SHALL
be downloaded at runtime and cached on-device. So SHALL code under the GPL
that the app runs in pages, and only when the user asks for it: uBlock
Origin's scriptlets (CB-024). Neither SHALL be committed to this repo or
bundled into a release artifact.

#### Scenario: A blocking feature needs list data

- **THEN** the service fetches it from upstream at runtime
- **AND** no copy of the list enters `assets/` or the APK/IPA

#### Scenario: A copy of a downloaded list is committed or built in

- **WHEN** a file is a copy of a list the app downloads: a filter list or a
  DNS blocklist by its upstream header, the ClearURLs rules, tor's GeoIP table
  or the time zone boundaries by more entries than a test's sample holds, or
  uBlock Origin's scriptlets by a module's header or as the device converts
  them
- **THEN** `test/js/copyleft_data_committed.test.js` fails on a tracked file,
  and `tool/check_artifact_licences.js` on a built APK, IPA or macOS app
  carrying one as a file, in a binary's strings or base64-encoded
- **AND** a hand-made sample, such as `test/fixtures/easylist_sample.txt`,
  passes both (`test/js/artifact_licences.test.js`)

#### Scenario: A dependency offers to bundle the data

- **GIVEN** a pod or package ships copyleft data as an optional part, such as
  Tor.framework's `Tor/GeoIP` subspec (IPFire Location Database, CC BY-SA 4.0)
- **THEN** that part is not used, and the device fetches the data at runtime
  instead (TOR-014)
- **AND** a structural test fails CI if the part is named in a build file
  (`test/js/tor_geoip_not_bundled.test.js`)
