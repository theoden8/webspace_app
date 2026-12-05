------------------------- MODULE activation_base -------------------------
(* The variables of formal/activation.tla, its constants, and the        *)
(* operators of the environment: the inputs' timing and the ghosts. A    *)
(* lock's turn (the SerialQueue's semantics) is activation_lock, one     *)
(* instance a lock, printed into activation_ops with the engines' own    *)
(* operators, which are printed from their definitions, as the tables'   *)
(* steps are (activation_tables); `Outcomes` and `Internal_Tables` are   *)
(* printed too (activation_steps). Hand-written.                         *)

EXTENDS Integers, Sequences, FiniteSets, activation_steps, activation_vars

CONSTANTS
    Containers,   \* TRUE: per-site containers; FALSE: the legacy shared jar
    ColdStart,    \* TRUE: from launch, with what the last session left in
                  \* the jar; FALSE: mid-session, sites already loaded
    Mistake,      \* "none" or a planted bug of the environment's operators
                  \* (HandMistake in test/formal_model/checks.dart); a
                  \* mistake in an engine is a printed mutant instead
    MaxInputs,    \* user and OS events in one behavior
    Tabbed,       \* sites whose tabs the model follows (TAB-003); every
                  \* site's in the code, so a config picks the few it checks
    MaxTabs,      \* tab ids a site can mint; a tab input needing one is
                  \* disabled once they are spent, as inputs are by MaxInputs
    Allowed       \* the inputs that may land: every one (Inputs), or the
                  \* few a printed world takes two actions with

N == 3
Pos == 1..N
Sites == 1..N
Flows == 1..MaxInputs
\* A site's tab ids: 1 is the tab it starts with, a tabbed site also has 2;
\* a new tab, a duplicate or the home tab after the last close takes the
\* next one (TabId.mint, which never repeats).
TabIds == 1..MaxTabs
NoQueued == [t |-> 0, h |-> 0]
\* Sites 1 and 2 share a base domain; site 3 is apart.
Base == <<1, 1, 2>>
\* Sites on a shared proxy route the activation repoints (LIR-024); the
\* page routes none.
Routed == {}
\* Whether one process-wide proxy rule covers every webview (PROXY-008),
\* so a slot that runs as another site leaves the loaded sites (LIR-024);
\* the pages bind a proxy per session.
GlobalProxy == FALSE
\* The link tabs a world starts with, each [s |-> owner, t |-> tab, h |->
\* the site it runs as while its owner routes links] (LIR-034); the pages
\* have none.
Links == {}
\* How the host scopes a proxy (PROXY-008): the sites in Contending share
\* one process-global rule, so a loaded one must run the Route of every
\* other; the pages bind a proxy per session, which leaves it empty.
Contending == {}
Route == <<1, 1, 1>>
\* Each site's Tor exit constraint, 0 for a site off Tor, and whether a Tor
\* runtime exists whose one ExitNodes an activation repoints; none here.
TorExit == <<0, 0, 0>>
TorRuntime == FALSE
\* How many sites may stay loaded, and how many resident before the
\* proactive cache clear: the device's (kResidencyCaps), which three sites
\* reach neither of.
MaxLoaded == 20
MaxResident == 10
\* The warm tabs a slot keeps (TAB-023): its own, and the most its hosted
\* ones add (kWarmLimits).
WarmOwn == 3
WarmHosted == 2
\* The sites a link opens nested (LIR-011); the pages open none. A nested
\* open's proxy always applies in the model's environment.
Linked == {}
ProxyRefused == FALSE
\* Whether the platform may refuse a read, the nuke or a write of the shared
\* jar (ISO-014); the pages' jar never does.
JarRefuses == FALSE
\* Whether the platform may refuse to dispose a wake's headless check
\* (NOTIF-021); the pages' never does.
HeadlessCloseRefuses == FALSE
\* Whether the platform may refuse to open one, which the wake passes over
\* as a skip (NOTIF-016); the pages' never does.
HeadlessOpenRefuses == FALSE
\* The sites with notifications on, which a background wake checks
\* (NOTIF-016), and whether the app goes to the background at all; the
\* pages have none and stay on screen.
Notified == {}
Waking == FALSE
\* The DNS level each site asks for, -1 to follow the app-wide one, 0 for
\* off (WebViewModel.dnsBlockLevel), and the levels a download may pick
\* (DNS-019, DNS-021); the pages download none, which leaves the views
\* unbuilt and the DNS inputs off.
SiteLevel == [s \in Sites |-> -1]
DnsLevels == {}
\* Whether every mirror fails a fetch, which leaves the lists as they were
\* (DNS-022); the pages' mirrors always answer.
DnsFetchFails == FALSE
\* Whether the open archive's sites have grown past its slot, so a close
\* is refused before anything moves (ARCH-003); the pages' archive fits.
ArchiveTooBig == FALSE
\* What a webspace switch may stop showing (WEBSPACE-013), any of these,
\* and whether the device answers its check online; the pages switch
\* none.
Away == {}
Online == TRUE
\* The sites of the one open archive, which a close takes off the list
\* (ARCH-007, ARCH-014); the pages have none. Containers only: the archive
\* is not offered on the shared jar.
Archive == {}
\* The sites a delete may name (SiteDeletion); the pages delete none.
Deletable == {}
\* The sites a settings import carries, by id (SiteImport): a listed one
\* takes its place, one off it joins, and every other listed site stays
\* (BACKUP-003, BACKUP-017); the pages import none.
Importing == {}
\* Whether a world imports a backup at all; the code may import one any
\* time, an empty one too.
Imports == Importing # {}
\* The sites a home reset may unload off screen (SiteActivationController.
\* unload); the pages reset none.
Resettable == {}
\* The sites a settings edit may unload off screen (SiteActivationController.
\* settle); the pages edit none.
Settleable == {}
\* The sites whose webview the environment may let go of and frame again
\* (LetGo, Reframe): a renderer gone, a setting's rebuild; the pages let go
\* of none, so the worlds that do are the ones that set it.
Rebuilt == {}
\* Whether the page may go away (PageGone): Flutter unmounts it, and no tab
\* input lands after; the pages stay up.
PageGoes == FALSE
\* The sites that start off the list and join it (Join): an add, an
\* archive's open; the pages add none.
Joining == {}
\* The joining sites that arrive under an id a listed site holds: an
\* archive opened beside the app-tier site a backup brought back (SEC-044);
\* the pages bring none. Each arrives under Holder's id.
Clashing == {}
Holder == CHOOSE t \in Sites \ Joining : TRUE
\* A fresh id (SiteId.mint), no site's own and no other fresh one.
FreshId(s) == N + s
IdSpace == Sites \cup {FreshId(s) : s \in Sites}
\* The sites whose webviews and containers the model follows: what a close
\* or a delete takes away, and the listed sites an import does not carry,
\* which keep theirs (BACKUP-017).
Boxed == Archive \cup Deletable \cup
         (IF Importing = {} THEN {} ELSE Sites \ Importing)
\* Incognito sites keep nothing to capture or restore, and a tab in
\* NoNavState keeps no back stack (a kiosk's); an archive's sites are both
\* (ARCH-006), and an incognito site keeps no back stack either
\* (WebViewModel.persistsNavState).
Incognito == Archive
NoNavState == Incognito
\* The sites a wake passes over that it would otherwise check headless
\* (WakeSkip): an incognito site keeps nothing a check could read; a local
\* page, a Tor route not up and an unbindable proxy are none in the pages.
Unwakeable == Incognito
\* The sites on the list, the only ones an input can name.
Listed == Sites \ gone

\* SitesMoved(from, to): models.insert(to, models.removeAt(from)), over
\* places 1..n.
Moved(i, from, to) ==
    CASE i = 0 -> 0
      [] i = from -> to
      [] from < to /\ from < i /\ i <= to -> i - 1
      [] to < from /\ to <= i /\ i < from -> i + 1
      [] OTHER -> i

\* The rows holding a listed site, and a listed row's place among them: the
\* code's list holds the listed sites alone, in the model's row order.
ListedPos == {q \in Pos : rows[q] \notin gone}
PlaceOf(q) == Cardinality({p \in ListedPos : p <= q})

\* The moves the user makes: a listed site from its place among the listed
\* to another's (SitesMoved(from, to), counted from 1).
MovePairs ==
    {mv \in (1..Cardinality(ListedPos)) \X (1..Cardinality(ListedPos)) :
        mv[1] # mv[2]}

\* The rows once the move [mv] is made: each listed row takes the site the
\* move brings to its place, and a row off the list keeps its site.
MovedRows(mv) ==
    [q \in Pos |->
        IF q \in ListedPos
        THEN rows[CHOOSE p \in ListedPos :
                    Moved(PlaceOf(p), mv[1], mv[2]) = PlaceOf(q)]
        ELSE rows[q]]

\* The rows once an import lands (BACKUP-017): the code's list keeps the
\* listed sites in their order and appends the ones the import brings
\* back, so the rows listed as it lands come first, in their order, and
\* the rows off the list follow, in theirs.
OffPos == Pos \ ListedPos
ImportedRows ==
    [q \in Pos |->
        IF q <= Cardinality(ListedPos)
        THEN rows[CHOOSE p \in ListedPos : PlaceOf(p) = q]
        ELSE rows[CHOOSE p \in OffPos :
                    Cardinality({r \in OffPos : r <= p})
                        = q - Cardinality(ListedPos)]]

\* The variables are activation_vars, printed from ModelVar, grouped here.
site == << rows, loaded, current, version, marker, tier, nested, headless, fore,
          page >>
sessions == << jar, stored, signedIn >>
turn == << holder, queue, dnsHolder, dnsQueue >>
ghosts == << newest, evictedShown, rebuiltWarm, seen >>
tabVars == << tabs, active, built, hist, warm, queued, held, epoch, file, minted,
             host, link, opener >>
blocking == << dns, told >>
archived == << gone, views, boxes >>
vars == << site, sessions, turn, fl, inputs, ghosts, last, tabVars, blocking,
           archived, ids >>

\* What two states must agree on to be one: everything but `last`.
View == << site, sessions, turn, fl, inputs, ghosts, tabVars, blocking,
           archived, ids >>

\* A nested screen covers the page: until it pops, no input the user makes
\* on the page lands, only a launch preload and the OS's memory pressure.
\* Off screen the user makes none either: what lands is the OS's (a
\* preload, memory pressure, a wake) and the app's return. What an input
\* needs of the constants (the app going to the background, a DNS level to
\* clear) is its table's guard.
NotUser == {"Preload", "Pressure", "Wake", "Background", "Foreground"}
Lands(a) ==
    /\ a \in Allowed
    /\ nested = 0 \/ a \in {"Preload", "Pressure"}
    /\ fore \/ a \in NotUser

\* Every action records itself; an input lands only where it may, so each
\* is its own action in TLC's coverage.
Did(a, f, o, s) ==
    /\ last' = [a |-> a, f |-> f, o |-> o, s |-> s]
    /\ a \in Inputs => Lands(a)

NoMarker == [t |-> 0, v |-> 0]


\* Steps that run between two awaits run before any event lands. A flow a
\* lock's turn is handed to takes it as any other step (activation_lock).
Internal == Internal_Tables
Calm == \A f \in Flows : fl[f].pc \notin Internal
Idle == \A f \in Flows : fl[f].pc = "done"

\* The next tab id a site takes (TabId.mint, which never repeats), while
\* the pool lasts; a tab input that needs one waits for none.
HasFresh(s) == minted[s] < MaxTabs
Mint(s) == minted[s] + 1

\* A flow starts on the next number while the inputs last: an input's, or
\* one a step starts in its own turn (Spawn), which counts as an input.
Starts == inputs < MaxInputs /\ inputs' = inputs + 1

\* An input lands only when every flow waits on a reply, as an event does in
\* Dart, and starts the flow numbered by its place among the inputs.
Input == Calm /\ Starts

\* The kinds of the flows in flight, which the inputs' guards read: a
\* pressure event lands on no pressure plan, a preload on no preload.
Kinds == {fl[g].kind : g \in Flows}

-----------------------------------------------------------------------------
\* The live activation: the newest, not superseded since it began. A ghost,
\* so the marker is held to it (the markerbytarget mutant).
LiveTarget == IF newest # 0 /\ fl[newest].v = version THEN fl[newest].site ELSE 0

=============================================================================
