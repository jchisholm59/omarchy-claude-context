import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui
import qs.Commons as Commons

// Claude Context: Claude Code's /context as a bar panel. A 20x10 grid where each
// cell is 0.5% of the context window, coloured by category; a legend with tokens
// and share; and a picker for the most recent sessions.
//
// Data comes from bin/claude-context, which runs /context on a throwaway fork of
// the session (claude -p --resume <id> --fork-session --no-session-persistence):
// no API call, ~3 s, and the real session is never written to. It only runs when
// the panel opens or you refresh it.
Panel {
  id: root
  moduleName: "jim.claude-context"
  ipcTarget: "jim.claude-context"

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  readonly property string helper: Qt.resolvedUrl("bin/claude-context").toString().replace(/^file:\/\//, "")
  readonly property string home: Quickshell.env("HOME")
  readonly property int gridCols: 20
  readonly property int gridRows: 10
  readonly property var categoryColours: ({
    "System prompt": "#8F9C8E",
    "System tools": "#61756A",
    "MCP tools": "#509475",
    "MCP server instructions": "#2DD5B7",
    "Custom agents": "#ACD4CF",
    "Memory files": "#E67E50",
    "Skills": "#E5C736",
    "Messages": "#8C83C9"
  })
  readonly property color otherColour: "#D2689C"
  readonly property color dim: Qt.darker(Commons.Color.popups.text, 1.6)
  readonly property color freeBorder: Util.alpha(Commons.Color.popups.text, 0.18)
  readonly property color bufferFill: Util.alpha(Commons.Color.urgent, 0.35)

  // ---- Usage tab (bin/claude-usage: local files only; claude-credit refreshes the credit numbers)
  property string tab: "usage"    // "usage" | "context"
  property var usage: null
  readonly property string usageHelper: Qt.resolvedUrl("bin/claude-usage").toString().replace(/^file:\/\//, "")
  readonly property string creditTool: home + "/.local/bin/claude-credit"
  readonly property var credit: usage && usage.credit ? usage.credit : null
  readonly property real reloadBelow: credit && credit.reloadBelow ? Number(credit.reloadBelow) : 5
  readonly property bool creditLow: !!credit && credit.estimated && Number(credit.remaining) < reloadBelow
  readonly property bool creditNear: !!credit && credit.estimated && !creditLow && Number(credit.remaining) < reloadBelow + 3
  readonly property color warn: "#E5A936"
  // Plan limits (bin/claude-usage "limit": fractions, 1 = hit): amber from 80 %, red at 100 %
  readonly property var lim: usage && usage.limit ? usage.limit : null
  readonly property real limPeak: lim ? Math.max(Number(lim.fiveHour || 0), Number(lim.weekly || 0)) : 0
  readonly property bool limitHit: !!lim && lim.hit
  readonly property bool limitNear: !!lim && !limitHit && limPeak >= 0.8
  function limitResetAt(l) {
    l = l || lim
    if (!l) return 0
    var f = Number(l.fiveHour || 0) >= 1 ? l.fiveHourResetsAt : 0
    var w = Number(l.weekly || 0) >= 1 ? l.weeklyResetsAt : 0
    return Math.max(f || 0, w || 0)     // credits are in use until the later of the two resets
  }
  // Every Claude Code login (bin/claude-usage "accounts"): Home (~/.claude) plus second profiles such as
  // claude-dal (~/.claude-dal). With more than one, the bar and the Usage tab show them side by side.
  readonly property var accounts: usage && usage.accounts ? usage.accounts : []
  readonly property bool multi: accounts.length > 1
  // " · GMAIL" on the sections that are the home login's only (credit, spend, cap, tokens)
  readonly property string homeTag: multi ? " · " + String(accounts[0].label).toUpperCase() : ""
  function accPeak(a) { return Math.max(Number(a.fiveHour || 0), Number(a.weekly || 0)) }
  function accHasData(a) { return !!a && a.signedIn && Number(a.fetchedAt || 0) > 0 }
  readonly property bool anyHit: limitHit || accounts.some(function(a) { return root.accHasData(a) && a.hit })
  readonly property bool anyNear: !anyHit && (limitNear || accounts.some(function(a) { return root.accHasData(a) && root.accPeak(a) >= 0.8 }))
  // "H 6%", "D wk 85%" (or wk whenever no 5-hour window is running), "D ⚠ 2h 10m" (limit hit: time to reset), "H ⚠ $3.20" (using credits), "D –" (no numbers)
  function accountTag(a) {
    if (!accHasData(a)) return a.short + " –"
    if (a.hit) return a.short + " ⚠ " + (a.usingCredits ? money(a.extraSpent) : formatDuration(limitResetAt(a) * 1000 - nowMs))
    var f = Number(a.fiveHour || 0), w = Number(a.weekly || 0)
    // no 5-hour window running (Anthropic: 0 % and no reset time): the weekly figure is the one that's moving
    var wk = (w >= 0.8 && w > f) || (!a.fiveHourResetsAt && f === 0)
    return a.short + " " + (wk ? "wk " + Math.floor(w * 100) : Math.floor(f * 100)) + "%"
  }
  function accountTooltip(a) {
    var who = a.label + (a.email ? " (" + a.email + ")" : "")
    if (!accHasData(a)) return who + ": " + (a.status || "no numbers yet")
    var t = who + ": 5-hour " + Math.floor(Number(a.fiveHour || 0) * 100) + "%"
      + (a.fiveHourResetsAt ? ", resets in " + formatDuration(a.fiveHourResetsAt * 1000 - nowMs) : "")
      + " · weekly " + Math.floor(Number(a.weekly || 0) * 100) + "%"
    if (a.hit) t += a.usingCredits ? " · LIMIT REACHED: using credits" : " · LIMIT REACHED"
    if (a.extraEnabled) t += " · extra usage " + money(a.extraSpent) + " this month"
    return t
  }

  property var ctx: null          // last claude-context result
  property var sessions: []
  property string sessionId: ""   // "" = the newest session
  property bool pickerOpen: false
  property double nowMs: Date.now()

  readonly property bool running: ctxProc.running
  readonly property bool hasData: !!(ctx && ctx.window)
  readonly property var categories: hasData ? ctx.categories : []
  readonly property var cells: buildCells()

  function formatTokens(n) {
    n = Number(n || 0)
    if (n >= 1e9) return (n / 1e9).toFixed(1) + "B"
    if (n >= 1e6) return (n / 1e6).toFixed(1) + "M"
    if (n >= 1e3) return (n / 1e3).toFixed(1) + "K"
    return String(n)
  }

  function formatDuration(ms) {
    if (!(ms > 0)) return "now"
    var minutes = Math.floor(ms / 60000)
    var hours = Math.floor(minutes / 60)
    var days = Math.floor(hours / 24)
    if (days > 0) return days + "d " + (hours % 24) + "h"
    if (hours > 0) return hours + "h " + (minutes % 60) + "m"
    return Math.max(1, minutes) + "m"
  }

  // "claude-opus-5-5" -> "Opus 5.5", "claude-sonnet-4-5-20250929" -> "Sonnet 4.5"
  function friendlyModelName(id) {
    if (!id) return "Unknown"
    var parts = String(id).replace(/^claude-/, "").replace(/-\d{8}$/, "").replace(/\[.*\]$/, "").split("-")
    var words = [], version = []
    for (var i = 0; i < parts.length; i++) {
      var part = parts[i]
      if (part === "") continue
      if (/^\d/.test(part)) { version.push(part); continue }
      if (version.length) words.push(version.join("."))
      version = []
      words.push(part.charAt(0).toUpperCase() + part.slice(1))
    }
    if (version.length) words.push(version.join("."))
    return words.join(" ")
  }

  function money(v) { return "$" + Number(v || 0).toFixed(2) }
  function clock(t) { return t ? Qt.formatDateTime(new Date(t * 1000), "ddd HH:mm") : "" }
  function ago(t) {
    if (!t) return ""
    var ms = nowMs - t * 1000
    return ms < 60000 ? "just now" : formatDuration(ms) + " ago"
  }
  function hoursText(h) {
    if (h === null || h === undefined) return ""
    return formatDuration(h * 3600000)
  }
  function barLabel() {
    // one tag per login ("D 3%"), also with just one, so the bar always shows the current numbers
    if (accounts.length) {
      var tags = accounts.map(function(a) { return root.accountTag(a) })
      if (credit) tags.push((creditLow ? "⚠ " : "") + "$" + Number(credit.remaining || 0).toFixed(2))
      return tags.join(" · ")
    }
    if (limitHit) {
      var r = limitResetAt()
      if (lim.usingCredits) return "⚠ using credits " + money(lim.extraSpent)
      return "⚠ limit" + (r ? " · " + formatDuration(r * 1000 - nowMs) : "")
    }
    var parts = []
    if (limitNear) parts.push((Number(lim.fiveHour || 0) >= Number(lim.weekly || 0) ? "5h " : "wk ") + Math.floor(limPeak * 100) + "%")
    if (credit) parts.push((creditLow ? "⚠ " : "") + "$" + Number(credit.remaining || 0).toFixed(2))
    return parts.join(" · ")
  }
  function limitTooltip() {
    if (multi) return accounts.map(function(a) { return root.accountTooltip(a) }).join("\n") + "\n"
    if (!lim) return ""
    var t = "5-hour " + Math.floor(Number(lim.fiveHour || 0) * 100) + "%"
      + (lim.fiveHourResetsAt ? ", resets in " + formatDuration(lim.fiveHourResetsAt * 1000 - nowMs) : "")
      + " · weekly " + Math.floor(Number(lim.weekly || 0) * 100) + "%"
    if (limitHit) t = (lim.usingCredits ? "LIMIT REACHED: using credits" : lim.extraEnabled ? "LIMIT REACHED: monthly spend limit hit too" : "LIMIT REACHED: extra usage is off") + "\n" + t
    if (lim.extraEnabled) t += "\nExtra usage this month " + money(lim.extraSpent) + (lim.extraCap ? " of " + money(lim.extraCap) : "")
    return t + "\n"
  }
  function creditTooltip() {
    if (!credit) return limitTooltip() + "Click: usage · right-click: context"
    var t = limitTooltip() + "Claude credit " + money(credit.remaining) + (credit.estimated ? " (estimated)" : "")
    var sp = usage.spend || {}
    if (credit.estimated) {
      if (creditLow) t += "\nBelow " + money(reloadBelow) + ": auto-reload due or charged"
      else if (sp.reloadInH !== undefined && sp.reloadInH !== null) t += "\nAuto-reload at " + money(reloadBelow) + " in ~" + hoursText(sp.reloadInH) + " at the current pace"
    }
    if (credit.stale) t += "\nNot refreshed: " + credit.status
    return t + "\nClick: usage · right-click: context"
  }
  function refreshUsage(withCredit) {
    if (usageProc.running) return
    usageProc.command = withCredit
      // home login, then each second login (~/.claude-<name>) claude-credit can track
      ? ["sh", "-c", "[ -x \"$1\" ] && { \"$1\"; for d in \"$HOME\"/.claude-*/; do n=${d%/}; n=${n##*/.claude-};"
         + " [ -f \"$d.credentials.json\" ] && \"$1\" --profile \"$n\"; done; } >/dev/null 2>&1; exec \"$2\"",
         "sh", creditTool, usageHelper]
      : [usageHelper]
    usageProc.running = true
  }
  function showTab(t) {
    tab = t
    if (t === "context" && !ctx && !ctxProc.running) refresh()
  }
  function refreshCurrent() {
    if (tab === "context") refresh()
    else refreshUsage(true)
  }

  function isLoaded(name) { return !/deferred|^Free space$|^Autocompact buffer$/i.test(name) }
  function colourFor(name) { return categoryColours[name] || otherColour }

  function sessionLabel(s) {
    if (!s) return { title: running ? "Loading…" : "No session", meta: "" }
    var age = s.mtime ? formatDuration(nowMs - s.mtime * 1000) : ""
    var dir = String(s.cwd || "").replace(home, "~")
    return { title: s.title || String(s.id).slice(0, 8), meta: [dir, age ? age + " ago" : ""].filter(function(x) { return !!x }).join(" · ") }
  }

  // Loaded categories in /context order, then free space, then the autocompact buffer.
  function buildCells() {
    var total = gridCols * gridRows
    var out = []
    if (!hasData) {
      for (var e = 0; e < total; e++) out.push("free")
      return out
    }
    var cats = ctx.categories
    for (var i = 0; i < cats.length; i++) {
      var cat = cats[i]
      if (!isLoaded(cat.name) || !(cat.tokens > 0)) continue
      var n = Math.max(1, Math.round(cat.tokens / ctx.window * total))
      for (var j = 0; j < n; j++) out.push(colourFor(cat.name))
    }
    var bufferCells = 0
    for (var k = 0; k < cats.length; k++)
      if (/^Autocompact buffer$/i.test(cats[k].name)) bufferCells = Math.round(cats[k].tokens / ctx.window * total)
    while (out.length < total - bufferCells) out.push("free")
    while (out.length < total) out.push("buffer")
    out.length = total
    return out
  }

  function refresh() {
    if (ctxProc.running) return
    ctxProc.command = sessionId ? [helper, sessionId] : [helper]
    ctxProc.running = true
  }

  function loadSessions() {
    if (!listProc.running) listProc.running = true
  }

  function pickSession(s) {
    sessionId = sessions.length && s.id === sessions[0].id ? "" : s.id
    pickerOpen = false
    refresh()
  }

  onOpenedChanged: {
    if (!opened) { pickerOpen = false; return }
    nowMs = Date.now()
    refreshUsage(false)
    if (tab === "context") refresh()
  }

  Component.onCompleted: refreshUsage(false)

  Process {
    id: usageProc
    stdout: StdioCollector {
      onStreamFinished: {
        var data = null
        try { data = JSON.parse(text) } catch (e) {}
        if (data) root.usage = data
        root.nowMs = Date.now()
      }
    }
  }

  // The bar label: re-read the local files every 30 s (claude-credit's own timer refreshes
  // them from Anthropic every 2 minutes while Claude Code is in use).
  Timer {
    interval: 30000
    running: true
    repeat: true
    onTriggered: { root.nowMs = Date.now(); root.refreshUsage(false) }
  }

  Process {
    id: ctxProc
    stdout: StdioCollector {
      onStreamFinished: {
        var data = null
        try { data = JSON.parse(text) } catch (e) {}
        root.ctx = data || { error: "claude-context printed nothing" }
        root.nowMs = Date.now()
      }
    }
  }

  Process {
    id: listProc
    command: [root.helper, "--list"]
    stdout: StdioCollector {
      onStreamFinished: {
        var data = null
        try { data = JSON.parse(text) } catch (e) {}
        root.sessions = Array.isArray(data) ? data : []
      }
    }
  }

  Timer {
    interval: 30000
    running: root.opened
    repeat: true
    onTriggered: root.nowMs = Date.now()
  }

  // ---------------------------------------------------------------- bar icon

  TextMetrics { id: barMetrics; font.family: Style.font.family; font.pixelSize: Style.bar.iconFont; text: root.barLabel() }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󰕰"
    labelText: vertical ? "" : root.barLabel()
    slotSize: Style.bar.iconSlot + (labelText !== "" ? barMetrics.advanceWidth + Style.space(8) : 0)
    foreground: root.anyHit || root.creditLow ? Commons.Color.urgent : root.anyNear || root.creditNear ? root.warn
      : (root.bar ? root.bar.barForeground : Commons.Color.foreground)
    active: root.opened
    tooltipText: root.creditTooltip()
    onPressed: function(buttonCode) {
      if (buttonCode === Qt.RightButton) { root.showTab("context"); root.refresh(); root.open() }
      else { if (!root.opened) root.showTab("usage"); root.toggle() }
    }
  }

  // ---------------------------------------------------------------- panel

  component Bar: Item {
    id: barItem
    property real value: 0
    property bool alarm: false
    property bool thin: false
    implicitHeight: thin ? Style.space(6) : Style.space(8)
    Rectangle { anchors.fill: parent; radius: height / 2; color: Util.alpha(Commons.Color.popups.text, 0.10) }
    Rectangle {
      height: parent.height; radius: height / 2
      width: parent.width * Math.max(0, Math.min(1, barItem.value))
      color: barItem.alarm ? Commons.Color.urgent : Commons.Color.popups.text
    }
  }

  component Label: Text {
    color: Commons.Color.popups.text
    font.family: Style.font.family
    font.pixelSize: Style.font.body
    elide: Text.ElideRight
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(380))
    contentHeight: panel.fittedContentHeight(column.implicitHeight, Style.space(720))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onActivateRequested: root.refreshCurrent()
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) {
        if (t === "r" || t === "R") root.refreshCurrent()
        else if (t === "u" || t === "U") root.showTab("usage")
        else if (t === "c" || t === "C") root.showTab("context")
        else if (root.tab === "context" && (t === "s" || t === "S")) { root.pickerOpen = !root.pickerOpen; if (root.pickerOpen) root.loadSessions() }
      }

      Flickable {
        id: flick
        anchors.fill: parent
        contentWidth: width
        contentHeight: column.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        ColumnLayout {
          id: column
          width: flick.width
          spacing: Style.spacing.xl

          // Tabs
          RowLayout {
            Layout.fillWidth: true
            spacing: Style.spacing.sm
            Repeater {
              model: [{ id: "usage", label: "Usage" }, { id: "context", label: "Context" }]
              delegate: Button {
                required property var modelData
                Layout.fillWidth: true
                text: modelData.label
                foreground: Commons.Color.popups.text
                bordered: true
                selected: root.tab === modelData.id
                active: root.tab === modelData.id
                tooltipText: modelData.id === "usage" ? "Credit, spend, plan limits, tokens (U)" : "/context for a session (C)"
                onClicked: root.showTab(modelData.id)
              }
            }
          }

          // ================================================================ Usage tab
          ColumnLayout {
            id: usageTab
            Layout.fillWidth: true
            visible: root.tab === "usage"
            spacing: Style.spacing.xl
            readonly property var sp: root.usage && root.usage.spend ? root.usage.spend : ({})
            readonly property var cap: root.usage && root.usage.cap ? root.usage.cap : null
            readonly property var plan: root.usage && root.usage.plan ? root.usage.plan : null
            readonly property var tok: root.usage && root.usage.tokens ? root.usage.tokens : null

            Label {
              Layout.fillWidth: true
              visible: !root.usage
              text: "Reading usage…"
              color: root.dim
            }

            // ---- Plan limits, one block per account (Gmail, Dal, ...) first, when there is more than one login
            Repeater {
              model: root.multi ? root.accounts : []
              delegate: ColumnLayout {
                id: acc
                required property var modelData
                readonly property bool has: root.accHasData(modelData)
                Layout.fillWidth: true
                spacing: Style.spacing.sm
                PanelSectionHeader {
                  text: "PLAN LIMITS · " + acc.modelData.label.toUpperCase()
                    + (acc.modelData.id === "home" && usageTab.plan && usageTab.plan.tier ? " · " + usageTab.plan.tier.toUpperCase() : "")
                  foreground: Commons.Color.popups.text
                }
                Label {
                  Layout.fillWidth: true
                  visible: !!acc.modelData.email
                  text: acc.modelData.email || ""
                  color: root.dim
                  font.pixelSize: Style.font.bodySmall
                }
                Label {
                  Layout.fillWidth: true
                  visible: !!acc.modelData.status
                  wrapMode: Text.Wrap; elide: Text.ElideNone
                  text: acc.modelData.status || ""
                  color: acc.modelData.signedIn ? Commons.Color.urgent : root.dim
                  font.pixelSize: Style.font.bodySmall
                }
                Repeater {
                  model: acc.has ? [["Session (5-hour)", acc.modelData.fiveHour, acc.modelData.fiveHourResetsAt],
                                    ["Weekly (7-day)", acc.modelData.weekly, acc.modelData.weeklyResetsAt]] : []
                  delegate: ColumnLayout {
                    required property var modelData
                    readonly property real pct: Number(modelData[1] || 0)
                    Layout.fillWidth: true
                    spacing: Style.spacing.xxs
                    RowLayout {
                      Layout.fillWidth: true
                      Label { Layout.fillWidth: true; text: modelData[0] }
                      Label {
                        text: Math.round(pct * 100) + "%"
                        font.bold: true
                        color: pct >= 1 ? Commons.Color.urgent : pct >= 0.8 ? root.warn : Commons.Color.popups.text
                      }
                    }
                    Bar { Layout.fillWidth: true; value: pct; alarm: pct >= 1 }
                    Label {
                      Layout.fillWidth: true
                      wrapMode: Text.Wrap; elide: Text.ElideNone
                      visible: modelData[2] > 0
                      text: "Resets in " + root.formatDuration(modelData[2] * 1000 - root.nowMs) + " (" + root.clock(modelData[2]) + ")"
                        + (pct >= 1 ? (acc.modelData.usingCredits ? ": using credits until then (" + root.money(acc.modelData.extraSpent) + " this month)" : ": limit reached") : "")
                      color: root.dim; font.pixelSize: Style.font.bodySmall
                    }
                  }
                }
                Label {
                  Layout.fillWidth: true
                  visible: acc.has
                  text: "Checked " + root.ago(acc.modelData.fetchedAt)
                    + (acc.modelData.extraEnabled ? " · extra usage " + root.money(acc.modelData.extraSpent) + " this month" : " · extra usage off")
                  color: root.dim; font.pixelSize: Style.font.caption
                }
              }
            }

            // ---- Prepaid credit
            ColumnLayout {
              Layout.fillWidth: true
              visible: !!root.credit
              spacing: Style.spacing.sm
              PanelSectionHeader {
                text: (root.credit && root.credit.estimated ? "PREPAID CREDIT (ESTIMATED)" : "CREDIT (MONTHLY CAP LEFT)") + root.homeTag
                foreground: Commons.Color.popups.text
              }
              RowLayout {
                Layout.fillWidth: true
                Label {
                  text: root.credit ? root.money(root.credit.remaining) : ""
                  font.pixelSize: Style.font.body * 1.8
                  font.bold: true
                  color: root.creditLow ? Commons.Color.urgent : root.creditNear ? root.warn : Commons.Color.popups.text
                }
                Label {
                  Layout.fillWidth: true
                  horizontalAlignment: Text.AlignRight
                  visible: !!root.credit && root.credit.estimated
                  text: root.creditLow ? "Auto-reload due" : root.credit ? root.money(Number(root.credit.remaining) - root.reloadBelow) + " to the " + root.money(root.reloadBelow) + " reload" : ""
                  color: root.creditLow ? Commons.Color.urgent : root.dim
                }
              }

              // Meter: red zone below the auto-reload line, a tick at the line
              Item {
                id: creditMeter
                Layout.fillWidth: true
                visible: !!root.credit && root.credit.estimated
                implicitHeight: Style.space(14)
                readonly property real scale: root.credit
                  ? Math.max(20, Math.ceil(Math.max(Number(root.credit.remaining), Number(root.credit.setBalance || 0)) / 5) * 5) : 20
                readonly property real zoneW: width * Math.min(1, root.reloadBelow / scale)
                Rectangle {
                  anchors.fill: parent
                  radius: height / 2
                  color: Util.alpha(Commons.Color.popups.text, 0.10)
                }
                Rectangle {
                  x: 0
                  anchors.verticalCenter: parent.verticalCenter
                  height: parent.height * 0.55
                  radius: height / 2
                  width: root.credit ? Math.max(height, creditMeter.width * Math.min(1, Number(root.credit.remaining) / creditMeter.scale)) : 0
                  color: root.creditLow ? Commons.Color.urgent : root.creditNear ? root.warn : Commons.Color.popups.text
                  Behavior on width { NumberAnimation { duration: 160 } }
                }
                Rectangle {
                  x: 0; y: 0
                  width: creditMeter.zoneW
                  height: parent.height
                  radius: height / 2
                  color: Util.alpha(Commons.Color.urgent, 0.55)
                  border.width: 1
                  border.color: Util.alpha(Commons.Color.urgent, 0.7)
                }
                Rectangle {
                  x: creditMeter.zoneW - width / 2
                  y: -Style.space(3)
                  width: Math.max(2, Style.space(2))
                  height: parent.height + Style.space(6)
                  color: Commons.Color.urgent
                }
              }
              RowLayout {
                Layout.fillWidth: true
                visible: creditMeter.visible
                Label { text: "$0"; color: root.dim; font.pixelSize: Style.font.caption }
                Label { text: "  " + root.money(root.reloadBelow) + " reload"; color: Commons.Color.urgent; font.pixelSize: Style.font.caption }
                Item { Layout.fillWidth: true }
                Label { text: "$" + creditMeter.scale; color: root.dim; font.pixelSize: Style.font.caption }
              }

              Label {
                Layout.fillWidth: true
                wrapMode: Text.Wrap; elide: Text.ElideNone
                visible: !!root.credit && root.credit.estimated
                text: {
                  var sp = usageTab.sp
                  if (!root.credit) return ""
                  if (root.creditLow) return "Below " + root.money(root.reloadBelow) + ": auto-reload has charged or is about to. Check claude.ai's Usage page, then claude-credit --set <balance>."
                  if (sp.ratePerHour === undefined) return "Pace: not enough history yet (needs half an hour of checks)."
                  if (!(sp.ratePerHour > 0.001)) return "Pace: nothing spent in the last " + Math.round(sp.rateWindowH) + " h, so no reload in sight."
                  return "Pace " + root.money(sp.ratePerHour) + "/h over the last " + Math.round(sp.rateWindowH) + " h: auto-reload in ~"
                    + root.hoursText(sp.reloadInH) + " (about " + root.clock(root.usage.now + sp.reloadInH * 3600) + ")."
                }
              }
              Label {
                Layout.fillWidth: true
                wrapMode: Text.Wrap; elide: Text.ElideNone
                visible: !!root.credit && root.credit.estimated
                color: root.dim
                font.pixelSize: Style.font.bodySmall
                text: root.credit ? ((root.credit.reloadAmount ? "Auto-reload adds " + root.money(root.credit.reloadAmount) + ". " : "Reload amount not set (claude-credit --reload N). ")
                  + (root.credit.lastReloadAt ? "Last estimated reload " + root.clock(root.credit.lastReloadAt) + ". " : "")
                  + "Estimated from " + root.money(root.credit.setBalance) + " set " + root.clock(root.credit.setAt) + ", minus spend since.") : ""
              }
              Label {
                Layout.fillWidth: true
                wrapMode: Text.Wrap; elide: Text.ElideNone
                visible: !!root.credit && !root.credit.estimated
                color: root.dim
                text: "This is the monthly cap minus spent, not the prepaid balance. Run claude-credit --set <balance> (the \"Available for any task\" figure on claude.ai) to track that."
              }
              Label {
                Layout.fillWidth: true
                wrapMode: Text.Wrap; elide: Text.ElideNone
                visible: !!root.credit && root.credit.stale
                color: Commons.Color.urgent
                font.pixelSize: Style.font.bodySmall
                text: root.credit ? "Not refreshed: " + root.credit.status : ""
              }
            }

            // ---- Spend
            ColumnLayout {
              Layout.fillWidth: true
              visible: !!root.credit
              spacing: Style.spacing.sm
              PanelSectionHeader { text: "SPEND" + root.homeTag; foreground: Commons.Color.popups.text }
              RowLayout {
                Layout.fillWidth: true
                spacing: Style.spacing.xl
                Repeater {
                  model: [["Today", usageTab.sp.today], ["Last 24 h", usageTab.sp.day], ["7 days", usageTab.sp.week]]
                  delegate: ColumnLayout {
                    required property var modelData
                    Layout.fillWidth: true
                    Layout.preferredWidth: 1
                    spacing: 0
                    Label { text: root.money(modelData[1]); font.bold: true }
                    Label { text: modelData[0]; color: root.dim; font.pixelSize: Style.font.caption }
                  }
                }
              }
              // Hourly spend, last 24 h (oldest left)
              Row {
                id: hourChart
                Layout.fillWidth: true
                height: Style.space(36)
                spacing: Style.space(2)
                readonly property var hours: usageTab.sp.hours || []
                readonly property real peak: Math.max.apply(null, [0.01].concat(hours))
                Repeater {
                  model: hourChart.hours
                  delegate: Item {
                    required property var modelData
                    required property int index
                    width: (hourChart.width - hourChart.spacing * 23) / 24
                    height: hourChart.height
                    Rectangle {
                      anchors.bottom: parent.bottom
                      width: parent.width
                      height: Math.max(1, parent.height * modelData / hourChart.peak)
                      radius: Math.max(1, Style.space(2))
                      color: modelData > 0 ? Commons.Color.popups.text : Util.alpha(Commons.Color.popups.text, 0.12)
                    }
                    MouseArea {
                      id: hm
                      anchors.fill: parent
                      hoverEnabled: true
                    }
                    PanelToolTip {
                      visible: hm.containsMouse
                      text: (24 - index) + " h ago: " + root.money(modelData)
                    }
                  }
                }
              }
              RowLayout {
                Layout.fillWidth: true
                Label { text: "24 h ago"; color: root.dim; font.pixelSize: Style.font.caption }
                Item { Layout.fillWidth: true }
                Label { text: "peak " + root.money(hourChart.peak) + "/h"; color: root.dim; font.pixelSize: Style.font.caption }
                Item { Layout.fillWidth: true }
                Label { text: "now"; color: root.dim; font.pixelSize: Style.font.caption }
              }
            }

            // ---- Monthly cap
            ColumnLayout {
              Layout.fillWidth: true
              visible: !!usageTab.cap
              spacing: Style.spacing.sm
              PanelSectionHeader { text: "MONTHLY CREDIT SPEND LIMIT" + root.homeTag; foreground: Commons.Color.popups.text }
              RowLayout {
                Layout.fillWidth: true
                Label { Layout.fillWidth: true; text: usageTab.cap ? root.money(usageTab.cap.spent) + " of " + root.money(usageTab.cap.limit) : "" }
                Label { text: usageTab.cap && usageTab.cap.limit ? Math.round(usageTab.cap.spent / usageTab.cap.limit * 100) + "%" : ""; font.bold: true }
              }
              Bar { Layout.fillWidth: true; value: usageTab.cap && usageTab.cap.limit ? usageTab.cap.spent / usageTab.cap.limit : 0 }
              Label {
                Layout.fillWidth: true
                text: usageTab.cap ? "Resets " + Qt.formatDateTime(new Date(usageTab.cap.resetsAt * 1000), "ddd d MMM HH:mm") + " (in " + root.formatDuration(usageTab.cap.resetsAt * 1000 - root.nowMs) + ")" : ""
                color: root.dim; font.pixelSize: Style.font.bodySmall
              }
            }

            // ---- Plan limits (one login)
            ColumnLayout {
              Layout.fillWidth: true
              visible: !root.multi && !!usageTab.plan && usageTab.plan.limits.length > 0
              spacing: Style.spacing.sm
              PanelSectionHeader { text: "PLAN LIMITS" + (usageTab.plan && usageTab.plan.tier ? " · " + usageTab.plan.tier.toUpperCase() : ""); foreground: Commons.Color.popups.text }
              Repeater {
                model: usageTab.plan ? usageTab.plan.limits : []
                delegate: ColumnLayout {
                  required property var modelData
                  Layout.fillWidth: true
                  spacing: Style.spacing.xxs
                  RowLayout {
                    Layout.fillWidth: true
                    Label { Layout.fillWidth: true; text: modelData.label }
                    Label {
                      text: Math.round(modelData.percent * 100) + "%"
                      font.bold: true
                      color: modelData.percent >= 1 ? Commons.Color.urgent : modelData.percent >= 0.8 ? root.warn : Commons.Color.popups.text
                    }
                  }
                  Bar { Layout.fillWidth: true; value: modelData.percent; alarm: modelData.percent >= 1 }
                  Label {
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap; elide: Text.ElideNone
                    visible: modelData.resetsAt > 0
                    text: "Resets in " + root.formatDuration(modelData.resetsAt * 1000 - root.nowMs) + " (" + root.clock(modelData.resetsAt) + ")"
                      + (modelData.percent >= 1 ? (root.lim && root.lim.usingCredits ? ": using credits until then (" + root.money(root.lim.extraSpent) + " this month)" : ": limit reached") : "")
                    color: root.dim; font.pixelSize: Style.font.bodySmall
                  }
                }
              }
            }

            // ---- Tokens
            ColumnLayout {
              Layout.fillWidth: true
              visible: !!usageTab.tok
              spacing: Style.spacing.sm
              PanelSectionHeader { text: "TOKENS" + root.homeTag; foreground: Commons.Color.popups.text }
              RowLayout {
                Layout.fillWidth: true
                Label { Layout.fillWidth: true; text: usageTab.tok ? "Today " + root.formatTokens(usageTab.tok.today) : "" ; font.bold: true }
                Label {
                  text: usageTab.tok ? usageTab.tok.todayPrompts + " prompts · " + usageTab.tok.todaySessions + " sessions" : ""
                  color: root.dim
                }
              }
              Repeater {
                model: usageTab.tok ? Object.keys(usageTab.tok.byModel) : []
                delegate: RowLayout {
                  required property var modelData
                  Layout.fillWidth: true
                  Label { Layout.fillWidth: true; text: "  " + root.friendlyModelName(modelData); color: root.dim }
                  Label { text: root.formatTokens(usageTab.tok.byModel[modelData]); color: root.dim }
                }
              }
              Repeater {
                id: dayRows
                model: usageTab.tok ? usageTab.tok.days : []
                readonly property real peak: {
                  var m = 1, d = usageTab.tok ? usageTab.tok.days : []
                  for (var i = 0; i < d.length; i++) m = Math.max(m, Number(d[i].messageCount || 0))
                  return m
                }
                delegate: RowLayout {
                  required property var modelData
                  required property int index
                  Layout.fillWidth: true
                  spacing: Style.spacing.md
                  readonly property bool today: index === (usageTab.tok.days.length - 1)
                  Label {
                    text: Qt.formatDate(new Date(modelData.date + "T12:00:00"), "ddd")
                    Layout.preferredWidth: Style.space(34)
                    color: parent.today ? Commons.Color.popups.text : root.dim
                    font.bold: parent.today
                  }
                  Bar { Layout.fillWidth: true; value: Number(modelData.messageCount || 0) / dayRows.peak; thin: true }
                  Label {
                    text: root.formatTokens(modelData.messageCount)
                    Layout.preferredWidth: Style.space(52)
                    horizontalAlignment: Text.AlignRight
                    color: parent.today ? Commons.Color.popups.text : root.dim
                  }
                }
              }
            }

            // ---- Footer
            RowLayout {
              Layout.fillWidth: true
              Label {
                Layout.fillWidth: true
                color: root.dim
                font.pixelSize: Style.font.bodySmall
                text: usageProc.running ? "Checking…"
                  : root.credit ? "Credit checked " + root.ago(root.credit.checkedAt) + (usageTab.plan ? " · limits " + root.ago(usageTab.plan.updatedAt) : "")
                  : usageTab.plan ? "Limits checked " + root.ago(usageTab.plan.updatedAt) : ""
              }
              Button {
                text: "Refresh"
                foreground: Commons.Color.popups.text
                bordered: true
                enabled: !usageProc.running
                tooltipText: "Ask Anthropic for the credit numbers now (R)"
                onClicked: root.refreshUsage(true)
              }
            }
          }

          // ================================================================ Context tab
          ColumnLayout {
            id: contextTab
            Layout.fillWidth: true
            visible: root.tab === "context"
            spacing: Style.spacing.xl

          // Session picker
          Rectangle {
            Layout.fillWidth: true
            implicitHeight: pickRow.implicitHeight + Style.space(12)
            radius: Style.cornerRadius
            color: pickMouse.containsMouse || root.pickerOpen ? Util.alpha(Commons.Color.popups.text, 0.08) : "transparent"
            border.width: Math.max(1, Style.space(1))
            border.color: Util.alpha(Commons.Color.popups.text, 0.15)

            ColumnLayout {
              id: pickRow
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              anchors.leftMargin: Style.space(10)
              anchors.rightMargin: Style.space(10)
              spacing: Style.spacing.xxs
              Label {
                Layout.fillWidth: true
                text: root.sessionLabel(root.ctx ? root.ctx.session : null).title + "  ▾"
                font.bold: true
              }
              Label {
                Layout.fillWidth: true
                visible: text !== ""
                text: root.sessionLabel(root.ctx ? root.ctx.session : null).meta
                color: root.dim
                font.pixelSize: Style.font.bodySmall
              }
            }
            MouseArea {
              id: pickMouse
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: {
                root.pickerOpen = !root.pickerOpen
                if (root.pickerOpen) root.loadSessions()
              }
            }
          }

          // Session list
          ColumnLayout {
            Layout.fillWidth: true
            visible: root.pickerOpen
            spacing: Style.spacing.xs
            Label {
              visible: root.sessions.length === 0
              text: "Loading…"
              color: root.dim
            }
            Repeater {
              model: root.sessions
              delegate: Rectangle {
                id: item
                required property var modelData
                readonly property var info: root.sessionLabel(modelData)
                readonly property bool current: root.ctx && root.ctx.session && root.ctx.session.id === modelData.id
                Layout.fillWidth: true
                implicitHeight: itemCol.implicitHeight + Style.space(10)
                radius: Style.cornerRadius
                color: itemMouse.containsMouse ? Util.alpha(Commons.Color.popups.text, 0.08) : "transparent"
                ColumnLayout {
                  id: itemCol
                  anchors.left: parent.left
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  anchors.leftMargin: Style.space(10)
                  anchors.rightMargin: Style.space(10)
                  spacing: 0
                  Label { Layout.fillWidth: true; text: item.info.title; font.bold: item.current; color: item.current ? Commons.Color.accent : Commons.Color.popups.text }
                  Label { Layout.fillWidth: true; text: item.info.meta; color: root.dim; font.pixelSize: Style.font.bodySmall }
                }
                MouseArea {
                  id: itemMouse
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onClicked: root.pickSession(item.modelData)
                }
              }
            }
          }

          // Status / error while there's nothing to draw
          Label {
            Layout.fillWidth: true
            visible: !root.hasData
            wrapMode: Text.Wrap
            elide: Text.ElideNone
            text: root.running || !root.ctx ? "Running /context…" : "Couldn't read context: " + (root.ctx.error || "unknown error")
            color: root.running || !root.ctx ? root.dim : Commons.Color.urgent
          }

          // Headline: model, tokens used of the window
          RowLayout {
            Layout.fillWidth: true
            visible: root.hasData
            Label {
              Layout.fillWidth: true
              text: root.hasData ? root.friendlyModelName(root.ctx.model) : ""
            }
            Label {
              text: root.hasData ? root.formatTokens(root.ctx.used) + " / " + root.formatTokens(root.ctx.window)
                + " (" + Math.round(root.ctx.used / root.ctx.window * 100) + "%)" : ""
              font.bold: !root.running
              color: root.running ? root.dim : Commons.Color.popups.text
            }
          }

          // The grid: each cell is 0.5% of the window
          Grid {
            id: grid
            Layout.alignment: Qt.AlignHCenter
            columns: root.gridCols
            spacing: Style.space(4)
            readonly property real cell: Math.floor((column.width - spacing * (columns - 1)) / columns)
            opacity: root.running && root.hasData ? 0.6 : 1.0
            Repeater {
              model: root.cells
              delegate: Rectangle {
                required property var modelData
                width: grid.cell
                height: grid.cell
                radius: Math.max(2, Style.space(3))
                color: modelData === "free" ? "transparent" : modelData === "buffer" ? root.bufferFill : modelData
                border.width: modelData === "free" || modelData === "buffer" ? 1 : 0
                border.color: modelData === "buffer" ? Util.alpha(Commons.Color.urgent, 0.6) : root.freeBorder
              }
            }
          }

          // Legend: every category with its share; deferred tools are listed but not loaded
          ColumnLayout {
            Layout.fillWidth: true
            visible: root.hasData
            spacing: Style.spacing.sm
            Repeater {
              model: root.categories
              delegate: RowLayout {
                id: row
                required property var modelData
                readonly property bool loaded: root.isLoaded(modelData.name)
                readonly property bool isFree: /^Free space$/i.test(modelData.name)
                readonly property bool isBuffer: /^Autocompact buffer$/i.test(modelData.name)
                Layout.fillWidth: true
                spacing: Style.spacing.lg
                Rectangle {
                  implicitWidth: Style.space(10)
                  implicitHeight: Style.space(10)
                  radius: Math.max(2, Style.space(2))
                  color: row.isBuffer ? root.bufferFill : row.loaded ? root.colourFor(row.modelData.name) : "transparent"
                  border.width: row.loaded && !row.isBuffer ? 0 : 1
                  border.color: row.isBuffer ? Util.alpha(Commons.Color.urgent, 0.6) : root.freeBorder
                }
                Label {
                  Layout.fillWidth: true
                  text: row.modelData.name
                  color: row.loaded || row.isFree || row.isBuffer ? Commons.Color.popups.text : root.dim
                }
                Label {
                  text: root.formatTokens(row.modelData.tokens)
                  font.bold: row.loaded
                  color: row.loaded ? Commons.Color.popups.text : root.dim
                  horizontalAlignment: Text.AlignRight
                  Layout.preferredWidth: Style.space(52)
                }
                Label {
                  text: (row.modelData.tokens / root.ctx.window * 100).toFixed(1) + "%"
                  color: root.dim
                  horizontalAlignment: Text.AlignRight
                  Layout.preferredWidth: Style.space(44)
                }
              }
            }
          }

          Label {
            Layout.fillWidth: true
            visible: root.hasData && !!(root.ctx.session && root.ctx.session.lastRequest)
            wrapMode: Text.Wrap
            elide: Text.ElideNone
            color: root.dim
            font.pixelSize: Style.font.caption
            text: root.hasData && root.ctx.session
              ? "Last API call sent " + root.formatTokens(root.ctx.session.lastRequest) + " tokens. The breakdown is /context run on "
                + "a throwaway copy of the session, so tool sizes can differ slightly from the live one."
              : ""
          }

          // Footer: freshness and refresh
          RowLayout {
            Layout.fillWidth: true
            Label {
              Layout.fillWidth: true
              color: root.dim
              font.pixelSize: Style.font.bodySmall
              text: root.running ? "Running /context…"
                : root.ctx && root.ctx.updatedAt
                  ? (root.nowMs - root.ctx.updatedAt * 1000 < 60000 ? "Updated just now"
                     : "Updated " + root.formatDuration(root.nowMs - root.ctx.updatedAt * 1000) + " ago")
                  : ""
            }
            Button {
              text: "Refresh"
              foreground: Commons.Color.popups.text
              bordered: true
              enabled: !root.running
              tooltipText: "Run /context again (R)"
              onClicked: root.refresh()
            }
          }
          }
        }
      }
    }
  }
}
