# Popular Sites Specification

## Purpose

Once the user downloads the popular sites list, the address field of the "Add new site" screen completes what is typed from it, on the device. No build ships a list of sites of its own: nothing is suggested until the user downloads one.

SUGGEST-001 to SUGGEST-006 described a grid of suggested sites the user kept on the same screen; that grid is gone, and a backup or a device that still carries its list (`suggestedSites`, `suggested_sites`) reads it as nothing.

## Status

- **Date**: 2026-12-03
- **Status**: Completed

---

## Requirements

### Requirement: SUGGEST-007 - Popular Sites While Typing

While a popular sites list is downloaded, the address field of the "Add new site" screen SHALL offer the sites whose address begins with what is typed, best ranked first, matched on the device.

#### Scenario: Typing offers matching sites

**Given** the popular sites list is downloaded
**When** the user types `red` in the address field
**Then** up to six sites beginning with `red` are offered, `reddit.com` first
**And** picking one fills the address field with it

#### Scenario: What counts as a typed address

**Given** the popular sites list is downloaded
**When** the user types fewer than two characters, a path, a port or a space
**Then** nothing is offered
**And** a scheme or a leading `www.` is ignored

#### Scenario: One entry per site

**Given** the list names `www.youtube.com` and `m.youtube.com`
**Then** `youtube.com` is offered once
**And** only https origins on the default port are offered

#### Scenario: Ranking within a group

**Given** CrUX ranks origins only in groups (1000, 5000, 10000, ...)
**Then** within a group, a site the list names under more hostnames comes first, then the shorter host

#### Scenario: Nothing typed leaves the device

**When** the user types in the address field
**Then** the matching reads only the downloaded list, and no option's icon is fetched

---

### Requirement: SUGGEST-008 - Popular Sites List Download

The popular sites list SHALL be fetched only when the user taps Download, on its App Settings row (Behaviour, "Adding sites") or on the add-site screen's offer (SUGGEST-012), through the app-wide proxy, and only its top rows, and SHALL be kept on the device until cleared.

#### Scenario: Nothing until the user downloads

**Given** the user never tapped Download on the Popular sites row
**Then** nothing is fetched and the address field offers nothing

#### Scenario: Only the top of the list is fetched

**When** the user taps Download
**Then** the app asks the Chrome UX Report top list (github.com/zakird/crux-top-lists, data CC BY 4.0) for its first 256 KB through the app-wide proxy
**And** keeps the rows down to rank group 10000, about ten thousand origins
**And** a row cut off at the end of the range is dropped

#### Scenario: Kept until cleared

**Given** the list was downloaded
**When** the app restarts
**Then** the stored list is read where it is used (the add-site screen and its settings row), never at launch
**And** clearing it from the row removes the file and every match

#### Scenario: A failed download keeps the list

**Given** a list is stored
**When** a download fails, or brings back no usable row
**Then** the stored list stays as it was

---

### Requirement: SUGGEST-009 - Popular Sites Filter

The popular sites list SHALL filter out hosts under the top-level domains `.cn`, `.ru`, `.by`, `.kp`, `.рф`, `.бел`, `.中国`, `.中國`, `.xxx`, `.sex`, `.porn`, `.adult` and `.sexy`, and hosts carrying one of the filtered words in `kTopSitesFilteredWords`, on every read of the list; and SHALL drop, as it downloads, the rows under a domain one of its filter lists names, each fetched with the list (`TopSitesFilter`): HaGeZi's NSFW, gambling and pop-up ads lists (`wildcard/nsfw-onlydomains.txt`, `wildcard/gambling.mini-onlydomains.txt`, `wildcard/popupads-onlydomains.txt`) and its most abused top-level domains (`wildcard/spam-tlds-onlydomains.txt`) less the sites its allow list names (`wildcard/spam-tlds-allow-onlydomains.txt`), all under the DNS blocklist's mirrors, and StevenBlack's porn hosts (`alternates/porn-only/hosts`, from GitHub or jsDelivr). A filter's allow list exempts rows from that filter's own list only.

#### Scenario: A filtered domain is never offered

**Given** the downloaded list names `https://yandex.ru`
**When** the user types `ya`
**Then** `yandex.ru` is not offered

#### Scenario: Gambling sites are dropped as the list downloads

**Given** HaGeZi's gambling list names `bet365.com`
**When** the user downloads the popular sites list
**Then** `bet365.com` is neither stored nor offered

#### Scenario: An abused top-level domain is dropped unless its allow list names the site

**Given** HaGeZi's most abused TLDs name `icu`, and its allow list names `kept.icu`
**When** the user downloads the popular sites list
**Then** `cheap.icu` is dropped and `kept.icu` is kept
**And** a site another filter names is dropped even where the TLD allow list names it

#### Scenario: Adult sites are dropped as the list downloads

**Given** HaGeZi's NSFW list names `noodlemagazine.com`
**When** the user downloads the popular sites list
**Then** `hot.noodlemagazine.com` is neither stored nor offered

#### Scenario: No filter list, no download

**Given** no source serves one of the filter lists
**When** the user taps Download
**Then** the download fails, the CrUX list is not fetched, and the stored list stays as it was

#### Scenario: The filter holds on stored lists

**Given** a list stored by an earlier build
**When** it is read
**Then** the filter of the running build applies to it

---

### Requirement: SUGGEST-010 - Pinned Addresses and Sites Already Added

The address field SHALL offer each address in `kTopSitesPinned` first among its matches whenever the popular sites list is downloaded and what is typed begins that address or one of its words, and SHALL NOT offer any address, pinned or ranked, at which the user already has a site.

#### Scenario: A pinned address comes first

**Given** the popular sites list is downloaded
**When** the user types the start of a pinned address or of one of its words
**Then** that address is the first option

#### Scenario: Not offered once added

**Given** the user has a site at a pinned address
**When** the user types the start of it
**Then** that address is not offered

#### Scenario: Sites already added are not offered

**Given** the user has a site at `https://www.github.com`
**When** the user types `gi`
**Then** `github.com` is not offered

### Requirement: SUGGEST-011 - Keep Filter Lists

The Popular sites row SHALL offer a "Keep filter lists" switch, off by default, that trades storage for bandwidth: while it is on, a download keeps the filter lists it fetched in app cache storage, compressed, and a download within 30 days (`kTopSitesFiltersKept`) filters through the kept lists instead of fetching them again. While it is off, nothing but the filtered rows is kept, and turning it off removes the kept lists.

#### Scenario: Off, every download fetches every list

**Given** the switch is off
**When** the user downloads the popular sites list twice
**Then** each download fetches every filter list, and only the rows are stored

#### Scenario: On, a refresh within a month fetches only the rows

**Given** the switch is on and the user downloaded the list today
**When** the user downloads it again
**Then** only the CrUX rows are fetched, and the kept lists filter them

#### Scenario: Kept lists expire

**Given** the switch is on and the lists were kept more than 30 days ago
**When** the user downloads the list
**Then** every filter list is fetched again and kept

#### Scenario: Turning it off frees the storage

**Given** the switch is on and the lists are kept
**When** the user turns it off
**Then** the kept lists are removed

### Requirement: SUGGEST-012 - Offer the List Where It Is Used

While the popular sites list is not downloaded, the add-site screen SHALL offer it under the address field ("Suggest popular sites as you type", with the Popular sites row's explanation behind a hint button and a Download button), until it is downloaded or the user dismisses the offer. Dismissing it SHALL hide it for good (`AppPref.topSitesOffer`) and say where the list can still be downloaded.

#### Scenario: A new user is offered the list

**Given** the popular sites list was never downloaded
**When** the user opens the add-site screen
**Then** the offer shows under the address field

#### Scenario: Download from the offer

**Given** the offer shows
**When** the user taps Download
**Then** the list downloads as from its settings row, the offer goes, and typing suggests sites

#### Scenario: Dismissed for good

**Given** the offer shows
**When** the user taps its close button
**Then** the offer goes and a message names App Settings > Behaviour
**And** the add-site screen does not offer it again

#### Scenario: No offer once there is a list

**Given** the popular sites list is downloaded
**When** the user opens the add-site screen
**Then** no offer shows

---

## Data Model

### SharedPreferences Keys

| Key | Type | Description |
|-----|------|-------------|
| `top_sites_last_updated` | String (ISO 8601) | When the popular sites list was downloaded. |
| `top_sites_filters_kept` | String (ISO 8601) | When the kept filter lists were fetched (SUGGEST-011). |
| `topSitesKeepFilters` | bool | The Keep filter lists switch, an `AppPref` that rides backups. |
| `topSitesOffer` | bool | Whether the add-site screen still offers the list (SUGGEST-012), an `AppPref`. |

The popular sites rows are `rows.csv` in the app cache's `top_sites` directory, as CrUX wrote them less the filtered rows; kept filter lists sit beside them as `<filter>.gz`.

---

## Files

- `lib/services/top_sites_engine.dart` - Popular sites: which rows count, the filter, the pinned address, what a typed address matches
- `lib/services/top_sites_service.dart` - Popular sites download, storage and load
- `lib/screens/add_site.dart` - The address field completes from the popular sites
