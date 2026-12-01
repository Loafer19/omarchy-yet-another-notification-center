import QtQuick
import Quickshell
import qs.Commons
import qs.Ui
import "../Model.js" as Model
import "../vendor/yoyo-ui"

CursorSurface {
  id: root

  property string app: ""
  property string appIcon: ""
  property string summary: ""
  property string body: ""
  property string image: ""
  property string preview: ""
  property string glyph: ""
  property string time: ""
  property int urgency: 1
  property bool unread: false
  property bool showBody: true
  property bool showPreview: true
  property string actionLabel: "Trash"
  property bool actionEnabled: true
  property bool danger: true
  property bool copyEnabled: true
  property int edgeMargin: Style.space(6)
  // History stacks: the run's size on its head row (0: not a head), and
  // whether it is open.
  property int stackCount: 0
  property bool stackExpanded: false

  signal actionClicked()
  signal copyClicked()
  signal rowClicked()
  signal rowHovered()
  signal stackClicked()

  readonly property string copyText: {
    var body = String(root.body || "").replace(/^\s+|\s+$/g, "")
    if (body) return body
    return String(root.summary || "").replace(/^\s+|\s+$/g, "")
  }
  readonly property bool canCopy: root.copyEnabled && root.copyText !== ""
  property bool copied: false
  property string noticeTitle: ""
  property string noticeDetail: ""
  readonly property bool showingNotice: root.noticeTitle !== ""

  Timer {
    id: noticeClear
    interval: 1600
    onTriggered: {
      root.copied = false
      root.noticeTitle = ""
      root.noticeDetail = ""
    }
  }

  function copyFinished(ok, error) {
    root.copied = ok === true
    if (ok === true) root.showNotice("Copied", "")
    else root.showNotice("Copy failed", String(error || ""))
  }

  function showNotice(title, detail) {
    root.noticeTitle = String(title || "")
    root.noticeDetail = String(detail || "")
    noticeClear.restart()
  }

  readonly property int urgencyLevel: urgency >= 2 ? 2 : (urgency <= 0 ? 0 : 1)
  readonly property color urgencyColor: urgencyLevel === 2
    ? Theme.urgent
    : (urgencyLevel === 0 ? Theme.faint : Theme.accent)
  readonly property string urgencyLabel: urgencyLevel === 2 ? "Critical" : (urgencyLevel === 0 ? "Low" : "")

  foreground: Theme.fg
  fill: Theme.hoverFill
  bordered: unread || urgencyLevel === 2

  readonly property string previewSource: {
    if (!showPreview) return ""
    var stored = Model.storeImageUrl(preview) || Model.storeImageUrl(image)
    return stored
  }
  readonly property string smallIcon: {
    var stored = Model.storeImageUrl(appIcon)
    if (stored) return stored
    var name = Model.themedIconName(appIcon)
    if (!name) return ""
    return Quickshell.iconPath(name, true)
  }

  implicitHeight: Math.max(Style.space(56), contentCol.implicitHeight + Style.space(16))

  Rectangle {
    anchors.left: parent.left
    anchors.top: parent.top
    anchors.bottom: parent.bottom
    width: Style.space(3)
    radius: 1
    color: root.urgencyColor
  }

  MouseArea {
    anchors.fill: parent
    hoverEnabled: true
    acceptedButtons: Qt.LeftButton | Qt.RightButton
    cursorShape: Qt.PointingHandCursor
    onContainsMouseChanged: if (containsMouse) root.rowHovered()
    onClicked: function(mouse) {
      if (mouse.button === Qt.RightButton) root.actionClicked()
      else root.rowClicked()
    }
  }

  Row {
    id: row
    anchors.left: parent.left
    anchors.right: copyBtn.visible ? copyBtn.left : actionBtn.left
    anchors.leftMargin: root.edgeMargin + Style.space(4)
    anchors.rightMargin: Style.space(8)
    anchors.verticalCenter: parent.verticalCenter
    spacing: Style.space(10)

    Item {
      width: Style.space(36)
      height: Style.space(36)
      anchors.verticalCenter: parent.verticalCenter

      Image {
        anchors.fill: parent
        visible: root.previewSource !== ""
        source: root.previewSource
        sourceSize.width: width
        sourceSize.height: height
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
        smooth: true
      }

      Image {
        anchors.fill: parent
        visible: root.previewSource === "" && root.smallIcon !== ""
        source: root.smallIcon
        sourceSize.width: width
        sourceSize.height: height
        fillMode: Image.PreserveAspectFit
        asynchronous: true
        smooth: true
      }

      Text {
        anchors.centerIn: parent
        visible: root.previewSource === "" && root.smallIcon === ""
        textFormat: Text.PlainText
        text: root.glyph !== "" ? root.glyph : "\uDB80\uDC9A"
        color: root.urgencyColor
        font.family: Theme.fontFamily
        font.pixelSize: Theme.icon
      }
    }

    Column {
      id: contentCol
      width: parent.width - Style.space(46)
      spacing: Style.space(2)

      Row {
        width: parent.width
        spacing: Style.space(8)

        Text {
          width: parent.width - metaLabel.implicitWidth - (stackChip.visible ? stackChip.width + Style.space(8) : 0) - Style.space(8)
          elide: Text.ElideRight
          textFormat: Text.PlainText
          text: root.app !== "" ? root.app : "Notification"
          color: Theme.dim
          font.family: Theme.fontFamily
          font.pixelSize: Theme.caption
        }

        // "3 more" on a folded stack, "Fold" on an open one.
        Rectangle {
          id: stackChip
          visible: root.stackCount > 1
          width: visible ? stackLabel.implicitWidth + Style.space(10) : 0
          height: stackLabel.implicitHeight + Style.space(2)
          radius: height / 2
          color: stackMouse.containsMouse ? Theme.hoverFill : Theme.buttonFill
          z: 3

          Text {
            id: stackLabel
            anchors.centerIn: parent
            textFormat: Text.PlainText
            text: root.stackExpanded ? "Fold" : (root.stackCount - 1) + " more"
            color: Theme.accent
            font.family: Theme.fontFamily
            font.pixelSize: Theme.caption
          }

          MouseArea {
            id: stackMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onContainsMouseChanged: if (containsMouse) root.rowHovered()
            onClicked: root.stackClicked()
          }
        }

        Text {
          id: metaLabel
          textFormat: Text.PlainText
          text: (root.urgencyLabel !== "" ? root.urgencyLabel + " · " : "") + root.time
          color: root.urgencyLevel === 2 ? Theme.urgent : Theme.dim
          font.family: Theme.fontFamily
          font.pixelSize: Theme.caption
          font.bold: root.urgencyLevel === 2
        }
      }

      Text {
        width: parent.width
        visible: root.summary !== ""
        wrapMode: Text.WordWrap
        maximumLineCount: 2
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: root.summary
        color: Theme.fg
        font.family: Theme.fontFamily
        font.pixelSize: Theme.body
        font.bold: true
      }

      Text {
        width: parent.width
        visible: root.showBody && root.body !== ""
        wrapMode: Text.WordWrap
        maximumLineCount: 2
        elide: Text.ElideRight
        text: root.body
        textFormat: Text.PlainText
        color: Theme.dim
        font.family: Theme.fontFamily
        font.pixelSize: Theme.caption
      }
    }
  }

  Rectangle {
    id: copyBtn
    anchors.right: actionBtn.left
    anchors.top: parent.top
    anchors.bottom: parent.bottom
    z: 2
    visible: root.canCopy
    width: visible ? Style.space(40) : 0
    color: root.copied
      ? Util.alpha(Theme.accent, Style.hoverFillAlpha)
      : (copyMouse.containsMouse
        ? Theme.hoverFill
        : Theme.buttonFill)

    Text {
      anchors.centerIn: parent
      text: root.copied ? "󰄬" : "󰆏"
      color: root.copied ? Theme.accent : Theme.fg
      font.family: Theme.fontFamily
      font.pixelSize: Theme.icon
    }

    MouseArea {
      id: copyMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onContainsMouseChanged: if (containsMouse) root.rowHovered()
      // "Copied" only once wl-copy has succeeded (see copyFinished).
      onClicked: root.copyClicked()
    }

    PanelToolTip {
      delay: 0
      visible: copyMouse.containsMouse || root.copied
      text: root.copied ? "Copied" : "Copy message"
      fontFamily: Theme.fontFamily
    }
  }

  Rectangle {
    id: actionBtn
    anchors.right: parent.right
    anchors.top: parent.top
    anchors.bottom: parent.bottom
    z: 2
    width: Style.space(40)
    opacity: root.actionEnabled ? 1.0 : 0.45
    color: actionMouse.containsMouse && root.actionEnabled
      ? (root.danger ? Util.alpha(Theme.urgent, Style.hoverFillAlpha) : Theme.hoverFill)
      : Theme.buttonFill

    Text {
      anchors.centerIn: parent
      text: root.danger ? "\uDB80\uDDB4" : "\uDB80\uDC6F"
      color: actionMouse.containsMouse && root.danger ? Theme.urgent : Theme.fg
      font.family: Theme.fontFamily
      font.pixelSize: Theme.icon
    }

    MouseArea {
      id: actionMouse
      anchors.fill: parent
      enabled: root.actionEnabled
      hoverEnabled: true
      cursorShape: root.actionEnabled ? Qt.PointingHandCursor : Qt.ArrowCursor
      onContainsMouseChanged: if (containsMouse) root.rowHovered()
      onClicked: root.actionClicked()
    }

    PanelToolTip {
      visible: actionMouse.containsMouse && root.actionEnabled
      text: root.actionLabel
      fontFamily: Theme.fontFamily
    }
  }

  Rectangle {
    anchors.fill: parent
    z: 8
    radius: Style.cornerRadius
    visible: root.showingNotice
    color: Util.alpha(Theme.background, 0.82)

    Column {
      anchors.centerIn: parent
      width: parent.width - Style.space(16)
      spacing: Style.space(2)

      Text {
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: root.noticeTitle
        color: Theme.accent
        font.family: Theme.fontFamily
        font.pixelSize: Theme.body
        font.bold: true
      }

      Text {
        width: parent.width
        visible: root.noticeDetail !== ""
        horizontalAlignment: Text.AlignHCenter
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: root.noticeDetail
        color: Theme.fg
        font.family: Theme.fontFamily
        font.pixelSize: Theme.caption
      }
    }
  }
}
