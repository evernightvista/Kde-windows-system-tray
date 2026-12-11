/*
    SPDX-FileCopyrightText: 2011 Marco Martin <mart@kde.org>
    SPDX-FileCopyrightText: 2020 Konrad Materka <materka@gmail.com>
    SPDX-FileCopyrightText: 2026 Nathaniel Krebs <areyoufeelingitnowmrkrebs@gmail.com>

    SPDX-License-Identifier: LGPL-2.0-or-later
*/
pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts

import org.kde.draganddrop as DnD
import org.kde.kirigami as Kirigami
import org.kde.kitemmodels as KItemModels
import org.kde.ksvg as KSvg
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasmoid

import "js/trayorder.js" as TrayOrder

ContainmentItem {
    id: root

    readonly property bool vertical: Plasmoid.formFactor === PlasmaCore.Types.Vertical
    readonly property bool reverseLayout: Plasmoid.configuration.reverseIconOrder

    // The Windows 11–style system cluster: Network, Volume and Battery.
    // This is the single QML source of truth for the three plugin ids —
    // SystemTrayState.isSystemClusterApplet() and PlasmoidItem.qml both
    // read it via this property. Keep in sync with the matching literal
    // list in systemtraymodel.cpp (calculateEffectiveStatus) and with the
    // locked-entry check in ConfigGeneral.qml, which live in different
    // compilation units and can't share this array directly.
    readonly property var systemClusterPluginIds: [
        "org.kde.plasma.networkmanagement",
        "org.kde.plasma.volume",
        "org.kde.plasma.battery"
    ]

    Layout.minimumWidth: vertical ? Kirigami.Units.iconSizes.small : mainLayout.implicitWidth + Kirigami.Units.smallSpacing
    Layout.minimumHeight: vertical ? mainLayout.implicitHeight + Kirigami.Units.smallSpacing : Kirigami.Units.iconSizes.small

    LayoutMirroring.enabled: !vertical && ((Application.layoutDirection === Qt.RightToLeft) !== reverseLayout)
    LayoutMirroring.childrenInherit: true

    readonly property alias systemTrayState: systemTrayState
    readonly property alias itemSize: tasksGrid.itemSize
    readonly property alias visibleLayout: tasksGrid
    readonly property alias hiddenLayout: expandedRepresentation.hiddenLayout
    readonly property bool oneRowOrColumn: tasksGrid.rowsOrColumns === 1
    // The Windows 11–style system cluster container (Network/Volume/Battery).
    // Exposed so CurrentItemHighLight can target it — rather than the whole
    // tray — when the Action Panel is open, so the Plasma 6 tabbar highlight
    // covers only the cluster (matching how a single active applet is
    // highlighted), not every SNI icon in the tray.
    readonly property alias clusterContainer: systemClusterContainer

    // Likewise exposed for CurrentItemHighLight: while the hidden-icons
    // popup is open, only the expander arrow gets the active highlight —
    // not the whole tray (which lit up every icon along with the arrow).
    readonly property alias expanderArrow: expander

    // Windows opens Quick Settings with Win+A, so ship the same default for
    // this widget's activation shortcut instead of leaving users with an empty
    // "custom shortcut". `shortcutDefaultApplied` makes this a one-time default:
    // a shortcut the user clears afterwards is not resurrected on next login.
    readonly property string currentGlobalShortcut: Plasmoid.globalShortcut

    readonly property alias hiddenModel: hiddenModel

    // ───────────── Switching between popups ─────────────
    // Pressing a control on the panel takes focus from the popup, and
    // hideOnWindowDeactivate would then close it just before the click
    // switches it to the new content, so clicking the arrow while the
    // Action Panel is open made the popup close and re-open with no
    // transition. While the pointer is over a control that manages the popup
    // (the arrow, or a plasmoid icon) a focus loss must not close it; the
    // click handler switches it instead, and the popup animates the switch
    // in place (see ExpandedRepresentation.qml).
    property int popupControlHovers: 0

    function popupControlHoverChanged(hovered) {
        popupControlHovers = Math.max(0, popupControlHovers + (hovered ? 1 : -1));
        if (popupControlHovers === 0) {
            inactivePopupGuard.restart();
        }
    }

    // After switching, give the popup focus again so clicking elsewhere
    // closes it as usual.
    function refocusPopup() {
        if (systemTrayState.expanded) {
            Qt.callLater(() => dialog.requestActivate());
        }
    }

    // ───────────── Drag & drop: reorder, pin and unpin icons ─────────────
    // An icon is dragged with the DragHandler in AbstractItem, which reports
    // the pointer in GLOBAL (screen) coordinates. That lets this one
    // controller hit-test both the panel and the hidden-icons popup, which are
    // separate windows. See js/trayorder.js for the list logic.
    readonly property bool manualOrder: !Plasmoid.configuration.autoSort
    property bool dragActive: false
    property string dragItemId: ""
    property bool dragFromHidden: false      // the drag started in the popup
    property string dropZone: "none"         // "panel" | "popup" | "arrow" | "none"
    property int dropSlot: -1                // insertion slot within the drop zone (manual order only)
    property rect panelIndicator: Qt.rect(0, 0, 0, 0)
    property real dragGlobalX: 0
    property real dragGlobalY: 0
    property url dragGhostUrl: ""
    property size dragGhostSize: Qt.size(0, 0)
    // Holds the grab result itself, not just its URL: the temporary image file
    // backing that URL only lives as long as the result object, so letting it
    // go out of scope made the preview fail to load (or appear very late).
    property var dragGhostGrab: null

    // Ids of the icons currently in a zone, in display order, read straight
    // from the (sorted) tray model so it works even while the popup is closed.
    function trayIds(zone) {
        const m = Plasmoid.systemTrayModel;
        const idRole = nonClusterModel.filterRole;      // role of "itemId"
        const statusRole = hiddenModel.filterRole;      // role of "effectiveStatus"
        const wanted = zone === "panel" ? PlasmaCore.Types.ActiveStatus : PlasmaCore.Types.PassiveStatus;
        const ids = [];
        for (let i = 0; i < m.rowCount(); ++i) {
            const idx = m.index(i, 0);
            if (m.data(idx, statusRole) !== wanted) {
                continue;
            }
            const id = m.data(idx, idRole);
            if (zone === "panel" && systemClusterPluginIds.indexOf(id) >= 0) {
                continue;
            }
            ids.push(id);
        }
        return ids;
    }

    function pointInside(item, gx, gy) {
        const p = item.mapFromGlobal(gx, gy);
        return p.x >= 0 && p.y >= 0 && p.x < item.width && p.y < item.height;
    }

    // True when model order runs against the +x / +y axis of tasksGrid
    // (mirrored horizontal layout, or bottom-to-top vertical layout).
    function panelFlipped() {
        return root.vertical ? tasksGrid.verticalLayoutDirection === GridView.BottomToTop
                             : tasksGrid.effectiveLayoutDirection === Qt.RightToLeft;
    }

    // Insertion slot (0..count) in the panel's icon row for a global point.
    function panelSlotAt(gx, gy) {
        const n = tasksGrid.count;
        const p = tasksGrid.mapFromGlobal(gx, gy);
        const flip = panelFlipped();
        const centers = [];
        for (let i = 0; i < n; ++i) {
            const d = tasksGrid.itemAtIndex(i);
            if (!d) {
                return -1;
            }
            // Delegate x/y are CONTENT coordinates; in a mirrored (or
            // bottom-to-top) grid contentX/Y is non-zero, so convert to the
            // grid's own coordinates, which is what the pointer position uses.
            const c = root.vertical ? (d.y - tasksGrid.contentY) + d.height / 2
                                    : (d.x - tasksGrid.contentX) + d.width / 2;
            centers.push(flip ? -c : c);
        }
        const pos = root.vertical ? p.y : p.x;
        return TrayOrder.slotForPosition(centers, flip ? -pos : pos);
    }

    // The drop line for a panel slot, in root coordinates.
    function panelIndicatorFor(slot) {
        const n = tasksGrid.count;
        if (n === 0 || slot < 0) {
            return Qt.rect(0, 0, 0, 0);
        }
        const atEnd = slot >= n;
        const d = tasksGrid.itemAtIndex(atEnd ? n - 1 : slot);
        if (!d) {
            return Qt.rect(0, 0, 0, 0);
        }
        // The edge of icon d that faces the insertion point.
        const leading = (!atEnd) !== panelFlipped();
        const origin = tasksGrid.mapToItem(root, 0, 0);
        const t = 2;
        const inset = Kirigami.Units.smallSpacing;
        if (root.vertical) {
            const top = d.y - tasksGrid.contentY;
            const edge = leading ? top : top + d.height;
            return Qt.rect(inset, origin.y + edge - t / 2, root.width - inset * 2, t);
        }
        const left = d.x - tasksGrid.contentX;
        const edge = leading ? left : left + d.width;
        return Qt.rect(origin.x + edge - t / 2, inset, t, root.height - inset * 2);
    }

    function beginDrag(item, fromHidden) {
        dragItemId = item.itemId;
        dragFromHidden = fromHidden;
        dropZone = "none";
        dropSlot = -1;
        dragGhostUrl = "";
        dragGhostSize = Qt.size(item.iconContainer.width, item.iconContainer.height);
        dragActive = true;
        // A snapshot of the icon follows the pointer (the real one is dimmed).
        dragGhostGrab = item.iconContainer.grabToImage(result => {
            if (root.dragActive) {
                root.dragGhostUrl = result.url;
            }
        });
    }

    function updateDrag(gx, gy) {
        if (!dragActive) {
            return;
        }
        dragGlobalX = gx;
        dragGlobalY = gy;
        const fromZone = dragFromHidden ? "popup" : "panel";
        let zone = "none";
        let slot = -1;
        if (systemTrayState.hiddenItemsShowing && hiddenLayout.visible && pointInside(hiddenLayout, gx, gy)) {
            zone = "popup";
            if (manualOrder) {
                const p = hiddenLayout.mapFromGlobal(gx, gy);
                slot = expandedRepresentation.hiddenGrid.slotAt(p.x, p.y);
            }
        } else if (expander.visible && pointInside(expander, gx, gy)) {
            zone = "arrow";
        } else if (pointInside(root, gx, gy) && !pointInside(systemClusterContainer, gx, gy)) {
            zone = "panel";
            if (manualOrder) {
                slot = panelSlotAt(gx, gy);
            }
        }
        // Moving between panel and popup edits the pinned lists, which do
        // nothing while "show all items" is on.
        const crossing = zone === "arrow" || (zone !== "none" && zone !== fromZone);
        if (crossing && Plasmoid.configuration.showAllItems) {
            zone = "none";
            slot = -1;
        }
        // Pointer moves are frequent: only touch anything when the target changed.
        if (zone !== dropZone || slot !== dropSlot) {
            dropZone = zone;
            dropSlot = slot;
            panelIndicator = (zone === "panel" && slot >= 0) ? panelIndicatorFor(slot) : Qt.rect(0, 0, 0, 0);
        }
    }

    function endDrag() {
        if (!dragActive) {
            return;
        }
        const id = dragItemId;
        const fromZone = dragFromHidden ? "popup" : "panel";
        const zone = dropZone;
        const slot = dropSlot;
        dragActive = false;
        dropZone = "none";
        dropSlot = -1;
        dragGhostUrl = "";
        panelIndicator = Qt.rect(0, 0, 0, 0);
        // Let the pointer handler finish before the model reshuffles under it.
        Qt.callLater(() => root.commitDrop(id, fromZone, zone, slot));
    }

    function commitDrop(id, fromZone, zone, slot) {
        if (zone === "none" || !id) {
            return;
        }
        // Dropping on the arrow means "the other zone": unpin from the panel,
        // or pin from the popup.
        const toZone = zone === "arrow" ? (fromZone === "panel" ? "popup" : "panel") : zone;
        const crossing = toZone !== fromZone;
        if (!crossing && (!manualOrder || slot < 0)) {
            return; // plain reorder, but automatic sorting is on
        }
        if (manualOrder) {
            const oldOrder = Plasmoid.configuration.itemOrder;
            const order = TrayOrder.newOrder(trayIds("panel"), trayIds("popup"), id, fromZone, toZone,
                                             zone === "arrow" ? -1 : slot, oldOrder);
            if (!TrayOrder.sameList(order, oldOrder)) {
                // Go through the C++ settings: writing Plasmoid.configuration
                // only reaches the tray model when Plasma saves it (1s timer),
                // which is what made drops show up seconds later.
                Plasmoid.setTrayItemOrder(order);
            }
        }
        if (crossing) {
            const cfg = Plasmoid.configuration;
            const lists = toZone === "panel"
                ? TrayOrder.pin(cfg.shownItems, cfg.hiddenItems, cfg.dismissedItems, id)
                : TrayOrder.unpin(cfg.shownItems, cfg.hiddenItems, cfg.dismissedItems, id);
            Plasmoid.setTrayItemLists(lists.shown, lists.hidden, lists.dismissed);
        }
    }

    Component.onCompleted: {
        // We need all the plasmoiditems to be there for correct working of shortcuts.
        // Instantiators create the plasmoiditems: ensure this is done after
        // this containmentitem actually  exists so they can be immediately parented properly
        // set active and not the model, as this will cause an assert deep in Qt
        activeInstantiator.active = true;
        hiddenInstantiator.active = true;
        clusterInstantiator.active = true;

        // One-time Windows-style Win+A default for the widget's activation
        // shortcut (see the comment on currentGlobalShortcut above).
        if (!Plasmoid.configuration.shortcutDefaultApplied) {
            Plasmoid.configuration.shortcutDefaultApplied = true;
            if (root.currentGlobalShortcut === "") {
                Plasmoid.globalShortcut = "Meta+A";
            }
        }
    }

    Connections {
        target: Plasmoid
        function onActivated() {
            systemTrayState.expanded = !systemTrayState.expanded;
        }
    }

    // Excludes the three system-cluster plugin ids from the source model so
    // they get exactly one delegate each, rendered by the dedicated
    // systemCluster row/column below instead of by tasksGrid. Each applet
    // must have exactly one live visual delegate.
    KItemModels.KSortFilterProxyModel {
        id: nonClusterModel
        filterRoleName: "itemId"
        filterRowCallback: (sourceRow, sourceParent) => {
            let value = sourceModel.data(sourceModel.index(sourceRow, 0, sourceParent), filterRole);
            return root.systemClusterPluginIds.indexOf(value) < 0;
        }
        Component.onCompleted: sourceModel = Plasmoid.systemTrayModel // avoid unnecessary binding, it causes loops
    }

    KItemModels.KSortFilterProxyModel {
        id: activeModel
        filterRoleName: "effectiveStatus"
        filterRowCallback: (sourceRow, sourceParent) => {
            let value = sourceModel.data(sourceModel.index(sourceRow, 0, sourceParent), filterRole);
            return value === PlasmaCore.Types.ActiveStatus;
        }
        Component.onCompleted: sourceModel = nonClusterModel // avoid unnecessary binding, it causes loops
    }

    // One id-filter + status-filter pair per system-cluster member, kept as
    // three independent chains (rather than one combined/sorted model) so
    // that Network/Volume/Battery order is guaranteed by source order below
    // instead of relying on model/registration order. Each yields 0 rows
    // when that plasmoid can't currently render, so the systemCluster row
    // fails gracefully instead of showing a fake icon.
    KItemModels.KSortFilterProxyModel {
        id: networkIdModel
        filterRoleName: "itemId"
        filterRowCallback: (sourceRow, sourceParent) => sourceModel.data(sourceModel.index(sourceRow, 0, sourceParent), filterRole) === "org.kde.plasma.networkmanagement"
        Component.onCompleted: sourceModel = Plasmoid.systemTrayModel
    }
    KItemModels.KSortFilterProxyModel {
        id: networkClusterModel
        filterRoleName: "effectiveStatus"
        filterRowCallback: (sourceRow, sourceParent) => sourceModel.data(sourceModel.index(sourceRow, 0, sourceParent), filterRole) === PlasmaCore.Types.ActiveStatus
        Component.onCompleted: sourceModel = networkIdModel
    }

    KItemModels.KSortFilterProxyModel {
        id: volumeIdModel
        filterRoleName: "itemId"
        filterRowCallback: (sourceRow, sourceParent) => sourceModel.data(sourceModel.index(sourceRow, 0, sourceParent), filterRole) === "org.kde.plasma.volume"
        Component.onCompleted: sourceModel = Plasmoid.systemTrayModel
    }
    KItemModels.KSortFilterProxyModel {
        id: volumeClusterModel
        filterRoleName: "effectiveStatus"
        filterRowCallback: (sourceRow, sourceParent) => sourceModel.data(sourceModel.index(sourceRow, 0, sourceParent), filterRole) === PlasmaCore.Types.ActiveStatus
        Component.onCompleted: sourceModel = volumeIdModel
    }

    KItemModels.KSortFilterProxyModel {
        id: batteryIdModel
        filterRoleName: "itemId"
        filterRowCallback: (sourceRow, sourceParent) => sourceModel.data(sourceModel.index(sourceRow, 0, sourceParent), filterRole) === "org.kde.plasma.battery"
        Component.onCompleted: sourceModel = Plasmoid.systemTrayModel
    }
    KItemModels.KSortFilterProxyModel {
        id: batteryClusterModel
        filterRoleName: "effectiveStatus"
        filterRowCallback: (sourceRow, sourceParent) => sourceModel.data(sourceModel.index(sourceRow, 0, sourceParent), filterRole) === PlasmaCore.Types.ActiveStatus
        Component.onCompleted: sourceModel = batteryIdModel
    }

    // Watches all three cluster applets for expandedChanged, independent of
    // the rendering models above, so that indirect activation (e.g. a
    // global shortcut assigned directly to one of them) still reaches
    // systemTrayState.setActiveApplet — which redirects it to the Action
    // Panel — even though the three are excluded from activeModel/
    // hiddenModel and so wouldn't otherwise be observed by an Instantiator.
    KItemModels.KSortFilterProxyModel {
        id: clusterWatchModel
        filterRoleName: "itemId"
        filterRowCallback: (sourceRow, sourceParent) => {
            let value = sourceModel.data(sourceModel.index(sourceRow, 0, sourceParent), filterRole);
            return root.systemClusterPluginIds.indexOf(value) >= 0;
        }
        Component.onCompleted: sourceModel = Plasmoid.systemTrayModel
    }

    KItemModels.KSortFilterProxyModel {
        id: hiddenModel
        filterRoleName: "effectiveStatus"
        filterRowCallback: (sourceRow, sourceParent) => {
            let value = sourceModel.data(sourceModel.index(sourceRow, 0, sourceParent), filterRole);
            return value === PlasmaCore.Types.PassiveStatus
        }
        Component.onCompleted: sourceModel = Plasmoid.systemTrayModel // avoid unnecessary binding, it causes loops
    }

    Instantiator {
        id: hiddenInstantiator
        // It's important that those are inactive at creation time
        // to not create plasmoiditems too soon
        active: false
        model: hiddenModel
        delegate: Connections {
            required property QtObject applet
            required property int row
            target: applet
            function onExpandedChanged(expanded: bool) {
                if (expanded) {
                    systemTrayState.setActiveApplet(applet, row)
                }
            }
        }
    }

    Instantiator {
        id: activeInstantiator
        active: false
        model:activeModel
        delegate: Connections {
            required property QtObject applet
            required property int row
            target: applet
            function onExpandedChanged(expanded: bool) {
                if (expanded) {
                    systemTrayState.setActiveApplet(applet, row)
                }
            }
        }
    }

    Instantiator {
        id: clusterInstantiator
        // See clusterWatchModel above: this exists purely to observe
        // expandedChanged on the three system-cluster applets, which are
        // excluded from activeModel/hiddenModel and so aren't covered by
        // the two Instantiators above.
        active: false
        model: clusterWatchModel
        delegate: Connections {
            required property QtObject applet
            required property int row
            target: applet
            function onExpandedChanged(expanded: bool) {
                if (expanded) {
                    systemTrayState.setActiveApplet(applet, row)
                }
            }
        }
    }

    MouseArea {
        anchors.fill: parent

        onWheel: wheel => {
            // Don't propagate unhandled wheel events
            wheel.accepted = true;
        }

        SystemTrayState {
            id: systemTrayState
        }

        CurrentItemHighLight {
            location: Plasmoid.location
            parent: root
        }

        Connections {
            target: systemTrayState

            function onHiddenItemsRequestedChanged() { root.refocusPopup(); }
            function onActiveAppletChanged() { root.refocusPopup(); }
        }

        // Check again once the pointer has left the popup: if it is not
        // focused by then, nothing else would ever close it (see the timer
        // below). While the pointer is inside the popup the check is skipped.
        Connections {
            target: expandedRepresentation
            function onPopupHoveredChanged() {
                if (!expandedRepresentation.popupHovered) {
                    inactivePopupGuard.restart();
                }
            }
        }

        // Safety net: if the pointer has left the controls and the popup still
        // doesn't have focus (so nothing would ever close it), close it.
        Timer {
            id: inactivePopupGuard
            interval: 250
            onTriggered: {
                if (systemTrayState.expanded && dialog.visible && !dialog.active
                        && !expandedRepresentation.popupHovered
                        && !Plasmoid.configuration.pin && root.popupControlHovers === 0) {
                    systemTrayState.expanded = false;
                }
            }
        }

        // Drop line shown between icons while dragging (white on dark themes).
        Rectangle {
            z: 900
            enabled: false
            visible: root.dragActive && root.dropZone === "panel" && root.dropSlot >= 0
            x: root.panelIndicator.x
            y: root.panelIndicator.y
            width: root.panelIndicator.width
            height: root.panelIndicator.height
            radius: 1
            color: Kirigami.Theme.textColor
        }

        // The dragged icon, following the pointer.
        Image {
            id: dragGhost
            z: 1000
            enabled: false
            visible: root.dragActive && source != ""
            source: root.dragGhostUrl
            width: root.dragGhostSize.width
            height: root.dragGhostSize.height
            opacity: 0.85
            x: visible ? mapFromGlobalX() : 0
            y: visible ? mapFromGlobalY() : 0
            function mapFromGlobalX() { return parent.mapFromGlobal(root.dragGlobalX, root.dragGlobalY).x - width / 2; }
            function mapFromGlobalY() { return parent.mapFromGlobal(root.dragGlobalX, root.dragGlobalY).y - height / 2; }
        }

        DnD.DropArea {
            anchors.fill: parent

            preventStealing: true

            /** Extracts the name of the system tray applet in the drag data if present
            * otherwise returns null*/
            function systemTrayAppletName(event) {
                if (event.mimeData.formats.indexOf("text/x-plasmoidservicename") < 0) {
                    return null;
                }
                const plasmoidId = event.mimeData.getDataAsByteArray("text/x-plasmoidservicename");

                if (!Plasmoid.isSystemTrayApplet(plasmoidId)) {
                    return null;
                }
                return plasmoidId;
            }

            onDragEnter: event => {
                if (!systemTrayAppletName(event)) {
                    event.ignore();
                }
            }

            onDrop: event => {
                const plasmoidId = systemTrayAppletName(event);
                if (!plasmoidId) {
                    event.ignore();
                    return;
                }

                if (Plasmoid.configuration.extraItems.indexOf(plasmoidId) < 0) {
                    const extraItems = Plasmoid.configuration.extraItems;
                    extraItems.push(plasmoidId);
                    Plasmoid.configuration.extraItems = extraItems;
                }
            }
        }


        //Main Layout
        GridLayout {
            id: mainLayout

            rowSpacing: 0
            columnSpacing: 0
            anchors.fill: parent

            flow: root.vertical ? GridLayout.TopToBottom : GridLayout.LeftToRight

            GridView {
                id: tasksGrid

                // Explicitly define grid coordinates to prevent overlapping.
                // Three slots share this GridLayout: the ExpanderArrow,
                // ordinary items (tasksGrid), and the system cluster —
                // always in that order (left-to-right / top-to-bottom),
                // matching the Windows 11 system tray layout where the
                // expander is the leftmost element. Reversing swaps which
                // end the expander vs the cluster sit on; tasksGrid stays
                // in the middle. In horizontal orientation LayoutMirroring
                // (see root.LayoutMirroring above) handles the visual flip,
                // so column assignments are fixed.
                Layout.row: root.vertical ? 1 : 0
                Layout.column: root.vertical ? 0 : 1

                Layout.alignment: Qt.AlignCenter

                interactive: false //disable features we don't need
                flow: root.vertical ? GridView.LeftToRight : GridView.TopToBottom

                // Tell the grid to populate bottom-to-top when flipped on a vertical panel
                verticalLayoutDirection: (root.vertical && root.reverseLayout) ? GridView.BottomToTop : GridView.TopToBottom

                // The icon size to display when not using the auto-scaling setting
                readonly property int smallIconSize: Kirigami.Units.iconSizes.smallMedium

                readonly property bool autoSize: Plasmoid.configuration.scaleIconsToFit

                readonly property int gridThickness: root.vertical ? root.width : root.height
                // Should change to 2 rows/columns on a 56px panel (in standard DPI)
                readonly property int rowsOrColumns: autoSize ? 1 : Math.max(1, Math.min(count, Math.floor(gridThickness / (smallIconSize + Kirigami.Units.smallSpacing))))

                // Add margins only if the panel is larger than a small icon (to avoid large gaps between tiny icons)
                readonly property int cellSpacing: Kirigami.Units.smallSpacing * Plasmoid.configuration.iconSpacing
                readonly property int smallSizeCellLength: gridThickness < smallIconSize ? smallIconSize : smallIconSize + cellSpacing

                cellHeight: {
                    if (root.vertical) {
                        return autoSize ? itemSize + (gridThickness < itemSize ? 0 : cellSpacing) : smallSizeCellLength
                    } else {
                        return autoSize ? root.height : Math.floor(root.height / rowsOrColumns)
                    }
                }
                cellWidth: {
                    if (root.vertical) {
                        return autoSize ? root.width : Math.floor(root.width / rowsOrColumns)
                    } else {
                        return autoSize ? itemSize + (gridThickness < itemSize ? 0 : cellSpacing) : smallSizeCellLength
                    }
                }

                //depending on the form factor, we are calculating only one dimension, second is always the same as root/parent
                implicitHeight: root.vertical ? cellHeight * Math.ceil(count / rowsOrColumns) : root.height
                implicitWidth: !root.vertical ? cellWidth * Math.ceil(count / rowsOrColumns) : root.width

                readonly property int itemSize: {
                    if (autoSize) {
                        return Kirigami.Units.iconSizes.roundedIconSize(Math.min(Math.min(root.width, root.height) / rowsOrColumns, Kirigami.Units.iconSizes.enormous))
                    } else {
                        return smallIconSize
                    }
                }

                model: activeModel

                delegate: ItemLoader {
                    id: delegate

                    width: tasksGrid.cellWidth
                    height: tasksGrid.cellHeight

                    // We need to recalculate the stacking order of the z values due to how keyboard navigation works
                    // the tab order depends exclusively from this, so we redo it as the position in the list
                    // ensuring tab navigation focuses the expected items
                    Component.onCompleted: {
                        let item = tasksGrid.itemAtIndex(index - 1);
                        if (item) {
                            Plasmoid.stackItemBefore(delegate, item)
                        } else {
                            item = tasksGrid.itemAtIndex(index + 1);
                        }
                        if (item) {
                            Plasmoid.stackItemAfter(delegate, item)
                        }
                    }
                }
            }

            ExpanderArrow {
                id: expander

                // The expander is the leftmost (or topmost) slot, matching
                // the Windows 11 system tray layout. For vertical panels,
                // reverseLayout moves it to the bottom instead. In
                // horizontal orientation LayoutMirroring handles the
                // visual flip, so the column is always 0.
                Layout.row: root.vertical ? (root.reverseLayout ? 2 : 0) : 0
                Layout.column: root.vertical ? 0 : 0

                Layout.fillWidth: vertical
                Layout.fillHeight: !vertical
                Layout.alignment: vertical ? Qt.AlignVCenter : Qt.AlignHCenter
                iconSize: tasksGrid.itemSize
                // While an icon is being dragged the arrow is always shown, so
                // there is always somewhere to drop an icon to unpin it.
                visible: root.hiddenLayout.itemCount > 0 || (root.dragActive && !Plasmoid.configuration.showAllItems)

                HoverHandler {
                    onHoveredChanged: root.popupControlHoverChanged(hovered)
                }

                // Drop target highlight: dropping on the arrow pins/unpins.
                Rectangle {
                    anchors.fill: parent
                    anchors.margins: Math.round(Kirigami.Units.smallSpacing / 2)
                    z: -1
                    radius: 5
                    visible: root.dragActive && root.dropZone === "arrow"
                    color: Kirigami.Theme.textColor
                    opacity: 0.2
                }

                // What dropping here will do: a small pin badge when dragging an
                // icon up from the popup, an unpin badge when dragging one down
                // from the panel.
                Rectangle {
                    z: 1
                    visible: root.dragActive && root.dropZone === "arrow"
                    anchors.centerIn: parent
                    width: Kirigami.Units.iconSizes.small + Kirigami.Units.smallSpacing
                    height: width
                    radius: width / 2
                    color: Kirigami.Theme.backgroundColor
                    border.width: 1
                    border.color: Qt.alpha(Kirigami.Theme.textColor, 0.35)

                    Kirigami.Icon {
                        anchors.centerIn: parent
                        width: Kirigami.Units.iconSizes.small
                        height: width
                        source: root.dragFromHidden ? "window-pin" : "window-unpin"
                        fallback: "pin"
                    }
                }
            }

            // The Windows 11–style system cluster: Network, Volume and
            // Battery, always contiguous at the far end of the tray
            // (rightmost in horizontal, bottom in vertical), in that
            // fixed order. A lightweight Grid
            // positioner (not a GridView) is enough since there are at
            // most 3 items and no virtualization/wrapping is needed; each
            // Repeater below contributes 0 or 1 delegate depending on
            // whether that plasmoid can currently render (see the
            // <id>ClusterModel definitions above).
            //
            // systemClusterContainer wraps the Grid so a single decorative
            // hover/active background (systemClusterHighlight) can sit
            // behind all three delegates and extend a few pixels past the
            // Grid's own bounds, without changing the Grid's layout
            // footprint. The container takes over the GridLayout cell the
            // Grid used to occupy directly, mirroring the Grid's own
            // implicit size exactly, so nothing about the existing
            // panel/expander layout changes.
            Item {
                id: systemClusterContainer

                Layout.row: root.vertical ? (root.reverseLayout ? 0 : 2) : 0
                Layout.column: root.vertical ? 0 : 2
                Layout.alignment: Qt.AlignCenter

                implicitWidth: systemCluster.implicitWidth
                implicitHeight: systemCluster.implicitHeight

                // Purely observational: tracks pointer hover over the whole
                // cluster for the highlight below. A HoverHandler never
                // grabs the pointer, so it can't intercept or compete with
                // the delegates' existing MouseArea-based click handling
                // (see PlasmoidItem.qml) — it only ever reads hover state.
                HoverHandler {
                    id: systemClusterHover
                }

                // One continuous rounded surface behind the whole cluster,
                // Windows 11 taskbar style: invisible normally, a subtle
                // highlight on hover. Declared before (so painted behind)
                // the Grid below — plain sibling paint order rather than z,
                // per the existing per-delegate z: x + 1 in ItemLoader.qml,
                // so it can never end up drawn on top of an icon. It also
                // has no input handlers of its own, so it can never
                // intercept a click either.
                //
                // When the Action Panel is open this is intentionally
                // invisible (opacity 0): the Plasma 6 tabbar highlight
                // from CurrentItemHighLight — pointed at clusterContainer
                // via the actionPanelShowing branch in updateHighlightedItem
                // — provides the active/selected styling for the cluster
                // group in Plasma 6's native appearance, covering only the
                // cluster instead of the whole tray. Drawing this filled
                // rectangle too would double-highlight the cluster and would
                // not match Plasma 6's tabbar look.
                Rectangle {
                    id: systemClusterHighlight

                    readonly property real horizontalPadding: Kirigami.Units.smallSpacing
                    readonly property real verticalPadding: Math.round(Kirigami.Units.smallSpacing / 2)

                    anchors.centerIn: parent
                    width: parent.width + horizontalPadding * 2
                    height: parent.height + verticalPadding * 2

                    radius: 5
                    color: Kirigami.Theme.textColor

                    opacity: systemClusterHover.hovered && !systemTrayState.actionPanelShowing ? 0.08 : 0
                    Behavior on opacity {
                        NumberAnimation {
                            duration: Kirigami.Units.shortDuration
                        }
                    }
                }

                Grid {
                    id: systemCluster

                    anchors.fill: parent

                    // Force a single row (horizontal) or single column
                    // (vertical) rather than wrapping.
                    rows: root.vertical ? -1 : 1
                    columns: root.vertical ? 1 : -1
                    flow: root.vertical ? Grid.TopToBottom : Grid.LeftToRight
                    spacing: 0

                    Repeater {
                        model: networkClusterModel
                        delegate: ItemLoader {
                            width: tasksGrid.cellWidth
                            height: tasksGrid.cellHeight
                        }
                    }
                    Repeater {
                        model: volumeClusterModel
                        delegate: ItemLoader {
                            width: tasksGrid.cellWidth
                            height: tasksGrid.cellHeight
                        }
                    }
                    Repeater {
                        model: batteryClusterModel
                        delegate: ItemLoader {
                            width: tasksGrid.cellWidth
                            height: tasksGrid.cellHeight
                        }
                    }
                }
            }
        }

        Timer {
            id: expandedSync
            interval: 100
            onTriggered: systemTrayState.expanded = dialog.visible;
        }

        //Main popup
        PlasmaCore.AppletPopup {
            id: dialog
            objectName: "popupWindow"
            // Anchor the popup to the control that opened it instead of the
            // whole tray. AppletPopup centres the dialog on its visualParent,
            // so with root (the WHOLE tray) as the anchor every view drifted
            // sideways as the tray grew wider with more icons. Hidden-icons
            // grid -> the expander arrow; Action Panel and the cluster detail
            // flyouts reached from it (Network/Volume/Battery) -> the system
            // cluster, so quick settings stay put regardless of the icon
            // count, matching Windows 11. Ordinary applet flyouts keep the
            // upstream behaviour, centred on the tray.
            visualParent: systemTrayState.hiddenItemsRequested ? expander
                : (systemTrayState.actionPanelShowing || systemTrayState.isSystemClusterApplet(systemTrayState.activeApplet))
                    ? systemClusterContainer : root
            popupDirection: switch (Plasmoid.location) {
                case PlasmaCore.Types.TopEdge:
                    return Qt.BottomEdge
                case PlasmaCore.Types.LeftEdge:
                    return Qt.RightEdge
                case PlasmaCore.Types.RightEdge:
                    return Qt.LeftEdge
                default:
                    return Qt.TopEdge
            }
            margin: (Plasmoid.containmentDisplayHints & PlasmaCore.Types.ContainmentPrefersFloatingApplets) ? Kirigami.Units.largeSpacing : 0

            Behavior on margin {
                NumberAnimation {
                    // Since the panel animation won't be perfectly in sync,
                    // using a duration larger than the panel animation results
                    // in a better-looking animation.
                    duration: Kirigami.Units.veryLongDuration
                    easing.type: Easing.OutCubic
                }
            }

            floating: Plasmoid.location == PlasmaCore.Desktop

            removeBorderStrategy: Plasmoid.location === PlasmaCore.Types.Floating
                ? PlasmaCore.AppletPopup.AtScreenEdges
                : PlasmaCore.AppletPopup.AtScreenEdges | PlasmaCore.AppletPopup.AtPanelEdges


            hideOnWindowDeactivate: !Plasmoid.configuration.pin && root.popupControlHovers === 0
            visible: systemTrayState.expanded
            appletInterface: root

            backgroundHints: (Plasmoid.containmentDisplayHints & PlasmaCore.Types.ContainmentPrefersOpaqueBackground) ? PlasmaCore.AppletPopup.SolidBackground : PlasmaCore.AppletPopup.StandardBackground

            onVisibleChanged: {
                if (!visible) {
                    expandedSync.restart();
                } else {
                    dialog.requestActivate();
                    if (expandedRepresentation.plasmoidContainer.visible) {
                        expandedRepresentation.plasmoidContainer.forceActiveFocus();
                    } else if (expandedRepresentation.hiddenLayout.visible) {
                        expandedRepresentation.hiddenLayout.forceActiveFocus();
                    }
                }
            }
            mainItem: ExpandedRepresentation {
                id: expandedRepresentation

                Keys.onEscapePressed: event => {
                    systemTrayState.expanded = false
                }

                // Being there forces the items to fully load, and they will be reparented in the stack one by one, this item is *never* visible
                // it's important this item is parented to the popup, otherwise the full representation will be reparented every time the popup opens or closes
                Item {
                    id: preloadedStorage
                    visible: false
                }

                // Draws a line between the applet dialog and the panel
                KSvg.SvgItem {
                    id: separator
                    // Only draw for popups of panel applets, not desktop applets
                    visible: [PlasmaCore.Types.TopEdge, PlasmaCore.Types.LeftEdge, PlasmaCore.Types.RightEdge, PlasmaCore.Types.BottomEdge]
                        .includes(Plasmoid.location) && !dialog.margin
                    anchors {
                        topMargin: -dialog.topPadding
                        leftMargin: -dialog.leftPadding
                        rightMargin: -dialog.rightPadding
                        bottomMargin: -dialog.bottomPadding
                    }
                    z: 999 /* Draw the line on top of the applet */
                    elementId: (Plasmoid.location === PlasmaCore.Types.TopEdge || Plasmoid.location === PlasmaCore.Types.BottomEdge) ? "horizontal-line" : "vertical-line"
                    imagePath: "widgets/line"
                    // QTBUG-120464: Use AnchorChanges instead of bindings as it's officially supported: https://doc.qt.io/qt-6/qtquick-positioning-anchors.html#changing-anchors
                    states: [
                        State {
                            when: Plasmoid.location === PlasmaCore.Types.TopEdge
                            AnchorChanges {
                                target: separator
                                anchors {
                                    top: separator.parent.top
                                    left: separator.parent.left
                                    right: separator.parent.right
                                }
                            }
                            PropertyChanges {
                                separator.height: 1
                            }
                        },
                        State {
                            when: Plasmoid.location === PlasmaCore.Types.LeftEdge
                            AnchorChanges {
                                target: separator
                                anchors {
                                    left: separator.parent.left
                                    top: separator.parent.top
                                    bottom: separator.parent.bottom
                                }
                            }
                            PropertyChanges {
                                separator.width: 1
                            }
                        },
                        State {
                            when: Plasmoid.location === PlasmaCore.Types.RightEdge
                            AnchorChanges {
                                target: separator
                                anchors {
                                    top: separator.parent.top
                                    right: separator.parent.right
                                    bottom: separator.parent.bottom
                                }
                            }
                            PropertyChanges {
                                separator.width: 1
                            }
                        },
                        State {
                            when: Plasmoid.location === PlasmaCore.Types.BottomEdge
                            AnchorChanges {
                                target: separator
                                anchors {
                                    left: separator.parent.left
                                    right: separator.parent.right
                                    bottom: separator.parent.bottom
                                }
                            }
                            PropertyChanges {
                                separator.height: 1
                            }
                        }
                    ]
                }

                LayoutMirroring.enabled: Application.layoutDirection === Qt.RightToLeft
                LayoutMirroring.childrenInherit: true
            }
        }
    }
}
