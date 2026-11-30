import QtQuick
import qs.Commons
import qs.Commons as Commons

// Single telemetry gauge row with label, CLI parameter hint, live value/limit,
// percentage readout, and animated progress bar colored by load/thermal tone.
Column {
  id: root

  property string label: ""
  property string param: ""
  property string valueText: "—"
  property string percentText: ""
  property string extraText: ""
  property real ratio: 0
  property string tone: "normal"
  property color foreground: Commons.Color.foreground
  property color accent: Commons.Color.accent
  property color urgent: Commons.Color.urgent
  property string fontFamily: Style.font.family

  readonly property real clampedRatio: Math.max(0, Math.min(1, isFinite(ratio) ? ratio : 0))
  readonly property color fillColor: {
    if (tone === "critical") return urgent
    if (tone === "warn") return Qt.tint(accent, Qt.rgba(urgent.r, urgent.g, urgent.b, 0.55))
    return accent
  }

  width: parent ? parent.width : implicitWidth
  spacing: Style.space(4)

  Item {
    width: parent.width
    implicitHeight: Math.max(leftRow.implicitHeight, rightRow.implicitHeight)

    Row {
      id: leftRow
      anchors.left: parent.left
      anchors.right: rightRow.left
      anchors.rightMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(6)

      Text {
        textFormat: Text.PlainText
        text: root.label
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
        font.bold: true
      }

      Text {
        visible: root.param !== ""
        textFormat: Text.PlainText
        text: "--" + root.param
        color: root.foreground
        opacity: 0.45
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        elide: Text.ElideRight
        anchors.verticalCenter: parent.verticalCenter
      }

      Text {
        visible: root.extraText !== ""
        textFormat: Text.PlainText
        text: root.extraText
        color: root.foreground
        opacity: 0.55
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        anchors.verticalCenter: parent.verticalCenter
      }
    }

    Row {
      id: rightRow
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(6)

      Text {
        textFormat: Text.PlainText
        text: root.valueText
        color: root.tone === "critical" ? root.urgent : root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
      }

      Text {
        visible: root.percentText !== ""
        textFormat: Text.PlainText
        text: root.percentText
        color: root.foreground
        opacity: 0.55
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        anchors.verticalCenter: parent.verticalCenter
      }
    }
  }

  Item {
    width: parent.width
    implicitHeight: Style.space(6)

    Rectangle {
      id: track
      anchors.fill: parent
      radius: height / 2
      color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.12)
    }

    Rectangle {
      anchors.left: track.left
      anchors.verticalCenter: track.verticalCenter
      height: track.height
      radius: track.radius
      width: root.clampedRatio > 0 ? Math.max(track.height, track.width * root.clampedRatio) : 0
      color: root.fillColor

      Behavior on width { NumberAnimation { duration: Style.duration(260); easing.type: Easing.OutCubic } }
      Behavior on color { ColorAnimation { duration: Style.duration(200) } }
    }
  }
}
