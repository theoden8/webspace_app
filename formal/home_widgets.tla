---------------------------- MODULE home_widgets ----------------------------
(***************************************************************************)
(* The Android Webspace widget's state between the app, the launcher and   *)
(* its two grids (home-screen-widgets, HSW-002, HSW-005).                  *)
(*                                                                         *)
(* The app writes the snapshot on an IO thread, then draws every widget on *)
(* the main thread. A tap reaches the widget as a broadcast, later; its    *)
(* handler writes the widget's choices and draws, in one main-thread turn. *)
(* A draw decides the page and the columns and asks the launcher to fill   *)
(* both grids, which it does on a binder thread, later, each reading the   *)
(* snapshot and the choices again. A resize switches the face at once and *)
(* tells the widget later. A folder whose sites fit opens in the widget  *)
(* at either size, else the panel, which writes nothing here. Removing the *)
(* widget forgets its choices.                                            *)
(*                                                                         *)
(*   Inv_Settled      with nothing in flight, the face shown, its page,    *)
(*                    both grids and their columns agree with the choices  *)
(*                    and the snapshot.                                    *)
(*   Inv_NoOrphan     no choices are kept for a widget that is gone.       *)
(*                                                                         *)
(* Each mistake below is a constant; the base config sets every one FALSE. *)
(***************************************************************************)
EXTENDS FiniteSets

CONSTANTS
    Spaces,          \* webspaces the app may hold
    None,            \* no webspace
    Layouts,         \* Automatic, Grid, List
    OneList,         \* mistake: the folders grid lists the open webspace's sites
    SkipSitesNotify, \* mistake: a draw does not ask for the sites grid again
    SkipResizeDraw,  \* mistake: a resize is not followed by a draw
    WriteWhenGone    \* mistake: a broadcast for a removed widget still writes

Faces == {"panel", "inPlace"}
Msgs == {[k |-> "open", s |-> s] : s \in Spaces}
        \cup {[k |-> "back"], [k |-> "layout"], [k |-> "options"]}
Grids == {"folders", "sites"}

VARIABLES
    spaces,      \* the snapshot's webspaces
    refresh,     \* a draw the app queued after writing the snapshot
    live,        \* the widget is placed
    kept,        \* its choices are stored
    opened,      \* the webspace it has open (its choice), or None
    layout,      \* its layout choice
    face,        \* the face the launcher shows, by size
    inbox,       \* broadcasts sent and not yet handled
    page,        \* the in-place face's page as last drawn: None for folders
    columns,     \* the columns last drawn
    asked,       \* grids the launcher was asked to fill and has not
    folders,     \* what the folders grid lists: a set of webspaces, or the sites of one
    sites,       \* the webspace whose sites the sites grid lists, or None
    form         \* what each grid's items were laid out by when filled

vars == << spaces, refresh, live, kept, opened, layout, face, inbox, page,
           columns, asked, folders, sites, form >>

Open == IF opened \in spaces THEN opened ELSE None

\* What a layout comes to at a size: Automatic packs by the size.
Place(l, f) == << l, f >>

TypeOK ==
    /\ spaces \subseteq Spaces
    /\ refresh \in BOOLEAN /\ live \in BOOLEAN /\ kept \in BOOLEAN
    /\ opened \in Spaces \cup {None}
    /\ layout \in Layouts
    /\ face \in Faces
    /\ inbox \subseteq Msgs
    /\ page \in Spaces \cup {None}
    /\ asked \subseteq Grids
    /\ sites \in Spaces \cup {None}

Init ==
    /\ spaces = Spaces
    /\ refresh = FALSE /\ live = TRUE /\ kept = TRUE
    /\ opened = None
    /\ layout \in Layouts
    /\ face \in Faces
    /\ inbox = {}
    /\ page = None
    /\ columns = Place(layout, face)
    /\ asked = {}
    /\ folders = [list |-> "spaces", of |-> Spaces]
    /\ sites = None
    /\ form = [g \in Grids |-> Place(layout, face)]

\* A draw: the page and columns from the choices and snapshot as they are,
\* and both grids asked to fill (HomeWidgetProvider.draw).
Draw(o, l) ==
    /\ page' = (IF o \in spaces THEN o ELSE None)
    /\ columns' = Place(l, face)
    /\ asked' = IF SkipSitesNotify THEN asked \cup {"folders"} ELSE Grids

\* The app writes the snapshot and queues a draw (HomeWidgetChannel).
Publish ==
    /\ \E s \in spaces : spaces' = spaces \ {s}
    /\ refresh' = TRUE
    /\ UNCHANGED << live, kept, opened, layout, face, inbox, page, columns,
                    asked, folders, sites, form >>

Refresh ==
    /\ refresh
    /\ refresh' = FALSE
    /\ Draw(opened, layout)
    /\ UNCHANGED << spaces, live, kept, opened, layout, face, inbox, folders,
                    sites, form >>

\* A tap on the widget sends a broadcast.
Tap ==
    /\ live
    /\ \E m \in Msgs \ {[k |-> "options"]} :
        /\ m.k = "open" => (page = None /\ m.s \in spaces)
        /\ m.k = "back" => page # None
        /\ inbox' = inbox \cup {m}
    /\ UNCHANGED << spaces, refresh, live, kept, opened, layout, face, page,
                    columns, asked, folders, sites, form >>

\* The launcher shows another face at once and tells the widget later.
Resize ==
    /\ live
    /\ \E f \in Faces \ {face} : face' = f
    /\ inbox' = IF SkipResizeDraw THEN inbox ELSE inbox \cup {[k |-> "options"]}
    /\ UNCHANGED << spaces, refresh, live, kept, opened, layout, page, columns,
                    asked, folders, sites, form >>

\* WebspaceWidget.onReceive: write the choice and draw, for a placed widget.
Receive ==
    \E m \in inbox :
        /\ inbox' = inbox \ {m}
        /\ IF live \/ WriteWhenGone
              THEN LET o == CASE m.k = "open" -> m.s
                                  [] m.k = "back" -> None
                                  [] OTHER -> opened
                       l == IF m.k = "layout"
                               THEN CHOOSE x \in Layouts \ {layout} : TRUE
                               ELSE layout
                   IN /\ opened' = o
                      /\ layout' = l
                      /\ kept' = (kept \/ m.k \in {"open", "back", "layout"})
                      /\ Draw(o, l)
              ELSE UNCHANGED << opened, layout, kept, page, columns, asked >>
        /\ UNCHANGED << spaces, refresh, live, face, folders, sites, form >>

\* The launcher fills a grid it was asked to, reading snapshot and choices
\* as they are now (HomeWidgetListService.Factory.onDataSetChanged).
Fill ==
    \E g \in asked :
        /\ asked' = asked \ {g}
        /\ IF g = "folders"
              THEN /\ folders' = IF OneList /\ Open # None
                                    THEN [list |-> "sites", of |-> Open]
                                    ELSE [list |-> "spaces", of |-> spaces]
                   /\ UNCHANGED sites
              ELSE /\ sites' = Open
                   /\ UNCHANGED folders
        /\ form' = [form EXCEPT ![g] = Place(layout, face)]
        /\ UNCHANGED << spaces, refresh, live, kept, opened, layout, face,
                        inbox, page, columns >>

\* The user removes the widget: onDeleted forgets its choices.
Remove ==
    /\ live
    /\ live' = FALSE /\ kept' = FALSE
    /\ UNCHANGED << spaces, refresh, opened, layout, face, inbox, page,
                    columns, asked, folders, sites, form >>

Next == Publish \/ Refresh \/ Tap \/ Resize \/ Receive \/ Fill \/ Remove

Spec == Init /\ [][Next]_vars

Quiet == ~refresh /\ inbox = {} /\ asked = {}

\* Nothing in flight: what the widget shows is what it holds (HSW-002).
Inv_Settled ==
    (Quiet /\ live) =>
        /\ folders = [list |-> "spaces", of |-> spaces]
        /\ columns = Place(layout, face)
        /\ form = [g \in Grids |-> Place(layout, face)]
        /\ page = Open
        /\ sites = Open

\* A removed widget leaves no choices behind (HSW-005).
Inv_NoOrphan == kept => live

\* Witnesses: each must be reachable, so the checks above are not vacuous.
Reach_SettledOpen == ~(Quiet /\ live /\ face = "inPlace" /\ page # None)
Reach_OpenedDeleted == ~(Quiet /\ live /\ opened # None /\ opened \notin spaces)
Reach_ShownStale == ~(live /\ face = "inPlace" /\ page # sites)
Reach_GoneWithMail == ~(~live /\ inbox # {})
=============================================================================
