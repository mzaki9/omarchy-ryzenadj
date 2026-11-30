import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Interactive tuning view for editing STAPM, PPT Fast/Slow, Tctl temp limits,
// and performance mode, then applying or saving them as the Custom preset.
Column {
  id: root

  property QtObject bar: null
  property color foreground: Commons.Color.foreground
  property color accent: Commons.Color.accent
  property color urgent: Commons.Color.urgent
  property color muted: Commons.Color.muted
  property string fontFamily: Style.font.family

  property int stapmW: 35
  property int fastW: 45
  property int slowW: 40
  property int tctlC: 85
  property string perfMode: "auto"
  property bool applying: false
  property bool hasLiveData: false
  property bool reapplyOnStart: false
  property bool reapplyOnDrift: false
  property bool autoNeedsSudo: false

  property string stapmLabel: "STAPM sustained"
  property string fastLabel: "PPT fast boost"
  property string slowLabel: "PPT slow avg"
  property string tctlLabel: "Tctl temp limit"
  property string perfModeHeader: "Performance mode"
  property string modeAutoLabel: "Keep"
  property string modeSavingLabel: "Power saving"
  property string modePerfLabel: "Max perf"
  property string applyLabel: "Apply settings"
  property string applyingLabel: "Applying…"
  property string loadLiveLabel: "Load live"
  property string saveCustomLabel: "Save preset"
  property string automationHeader: "Automation"
  property string reapplyStartLabel: "Reapply on start"
  property string reapplyStartDesc: "Apply saved preset silently when shell starts"
  property string reapplyDriftLabel: "Reapply on wake / drift"
  property string reapplyDriftDesc: "Restore saved preset after sleep, AC change, or EC reset"
  property string autoNeedsSudoHint: "Silent reapply requires the passwordless sudoers rule for /usr/bin/ryzenadj."

  signal stapmEdited(int value)
  signal fastEdited(int value)
  signal slowEdited(int value)
  signal tctlEdited(int value)
  signal perfModeSelected(string mode)
  signal applyRequested()
  signal loadLiveRequested()
  signal saveCustomRequested()
  signal reapplyStartToggled()
  signal reapplyDriftToggled()

  width: parent ? parent.width : implicitWidth
  spacing: Style.space(10)

  LimitSliderRow {
    label: root.stapmLabel
    flagName: "--stapm-limit"
    unit: "W"
    minimum: 10
    maximum: 80
    value: root.stapmW
    onValuePicked: function(v) { root.stapmEdited(v) }
  }

  LimitSliderRow {
    label: root.fastLabel
    flagName: "--fast-limit"
    unit: "W"
    minimum: 15
    maximum: 90
    value: root.fastW
    onValuePicked: function(v) { root.fastEdited(v) }
  }

  LimitSliderRow {
    label: root.slowLabel
    flagName: "--slow-limit"
    unit: "W"
    minimum: 10
    maximum: 85
    value: root.slowW
    onValuePicked: function(v) { root.slowEdited(v) }
  }

  LimitSliderRow {
    label: root.tctlLabel
    flagName: "--tctl-temp"
    unit: "°C"
    minimum: 60
    maximum: 100
    value: root.tctlC
    onValuePicked: function(v) { root.tctlEdited(v) }
  }

  PanelSeparator { foreground: root.foreground }

  Column {
    width: parent.width
    spacing: Style.space(6)

    PanelSectionHeader {
      text: root.perfModeHeader.toUpperCase()
      foreground: root.foreground
      fontFamily: root.fontFamily
    }

    Row {
      id: modeRow
      width: parent.width
      spacing: Style.space(6)
      readonly property real cellWidth: (width - spacing * 2) / 3

      Button {
        width: modeRow.cellWidth
        text: root.modeAutoLabel
        fontSize: Style.font.caption
        foreground: root.foreground
        fontFamily: root.fontFamily
        bordered: true
        active: root.perfMode === "auto"
        onClicked: root.perfModeSelected("auto")
      }

      Button {
        width: modeRow.cellWidth
        text: root.modeSavingLabel
        fontSize: Style.font.caption
        foreground: root.foreground
        fontFamily: root.fontFamily
        bordered: true
        active: root.perfMode === "power-saving"
        onClicked: root.perfModeSelected("power-saving")
      }

      Button {
        width: modeRow.cellWidth
        text: root.modePerfLabel
        fontSize: Style.font.caption
        foreground: root.foreground
        fontFamily: root.fontFamily
        bordered: true
        active: root.perfMode === "max-performance"
        onClicked: root.perfModeSelected("max-performance")
      }
    }
  }

  Row {
    width: parent.width
    spacing: Style.space(6)

    Button {
      text: root.applying ? root.applyingLabel : root.applyLabel
      fontSize: Style.font.bodySmall
      foreground: root.foreground
      fontFamily: root.fontFamily
      bordered: true
      active: true
      onClicked: if (!root.applying) root.applyRequested()
    }

    Button {
      text: root.saveCustomLabel
      fontSize: Style.font.bodySmall
      foreground: root.foreground
      fontFamily: root.fontFamily
      bordered: true
      onClicked: root.saveCustomRequested()
    }

    Button {
      visible: root.hasLiveData
      text: root.loadLiveLabel
      fontSize: Style.font.bodySmall
      foreground: root.foreground
      fontFamily: root.fontFamily
      bordered: true
      onClicked: root.loadLiveRequested()
    }
  }

  PanelSeparator { foreground: root.foreground }

  Column {
    width: parent.width
    spacing: Style.space(6)

    PanelSectionHeader {
      text: root.automationHeader.toUpperCase()
      foreground: root.foreground
      fontFamily: root.fontFamily
    }

    Toggle {
      width: parent.width
      label: root.reapplyStartLabel
      description: root.reapplyStartDesc
      checked: root.reapplyOnStart
      foreground: root.foreground
      accent: root.accent
      fontFamily: root.fontFamily
      titleSize: Style.font.bodySmall
      onClicked: root.reapplyStartToggled()
    }

    Toggle {
      width: parent.width
      label: root.reapplyDriftLabel
      description: root.reapplyDriftDesc
      checked: root.reapplyOnDrift
      foreground: root.foreground
      accent: root.accent
      fontFamily: root.fontFamily
      titleSize: Style.font.bodySmall
      onClicked: root.reapplyDriftToggled()
    }

    Text {
      visible: root.autoNeedsSudo && (root.reapplyOnStart || root.reapplyOnDrift)
      width: parent.width
      textFormat: Text.PlainText
      wrapMode: Text.WordWrap
      text: root.autoNeedsSudoHint
      color: root.muted
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
    }
  }

  component LimitSliderRow: Column {
    id: rowRoot

    property string label: ""
    property string flagName: ""
    property string unit: "W"
    property int minimum: 10
    property int maximum: 100
    property int value: 35

    signal valuePicked(int v)

    width: parent ? parent.width : implicitWidth
    spacing: Style.space(2)

    Item {
      width: parent.width
      implicitHeight: Math.max(labelText.implicitHeight, valText.implicitHeight)

      Row {
        anchors.left: parent.left
        anchors.right: valText.left
        anchors.rightMargin: Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(6)

        Text {
          id: labelText
          textFormat: Text.PlainText
          text: rowRoot.label
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          font.bold: true
        }

        Text {
          textFormat: Text.PlainText
          text: rowRoot.flagName
          color: root.muted
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          anchors.verticalCenter: parent.verticalCenter
          elide: Text.ElideRight
        }
      }

      Text {
        id: valText
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        text: Commons.I18n.formatNumber(Math.round(slider.liveValue), 0) + " " + rowRoot.unit
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
        font.bold: true
      }
    }

    PanelSlider {
      id: slider
      width: parent.width
      bar: root.bar
      minimum: rowRoot.minimum
      maximum: rowRoot.maximum
      step: 1
      integer: true
      value: rowRoot.value
      fillColor: root.accent
      knobColor: root.foreground
      onMoved: function(v) { rowRoot.valuePicked(Math.round(v)) }
      onReleased: function(v) { rowRoot.valuePicked(Math.round(v)) }
    }
  }
}
