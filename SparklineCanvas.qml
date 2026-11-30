import QtQuick
import qs.Commons
import qs.Commons as Commons
import "Model.js" as Model

// Rolling telemetry sparkline card for package power (W) and core temperature (°C).
Rectangle {
  id: root

  property var history: []
  property string chartMode: "both" // "both" | "power" | "temp"
  property real powerLimitW: 0
  property real tempLimitC: 95
  property color foreground: Commons.Color.foreground
  property color accent: Commons.Color.accent
  property color urgent: Commons.Color.urgent
  property color muted: Commons.Color.muted
  property string fontFamily: Style.font.family
  property string waitingText: "Collecting samples…"
  property string powerLegend: "Power"
  property string tempLegend: "Temp"
  property string limitLegend: "Limit"

  readonly property var powerStats: Model.computeSeriesStats(history, "powerW")
  readonly property var tempStats: Model.computeSeriesStats(history, "tempC")
  readonly property bool showPower: chartMode === "both" || chartMode === "power"
  readonly property bool showTemp: chartMode === "both" || chartMode === "temp"

  onHistoryChanged: canvas.requestPaint()
  onChartModeChanged: canvas.requestPaint()
  onPowerLimitWChanged: canvas.requestPaint()
  onTempLimitCChanged: canvas.requestPaint()
  onForegroundChanged: canvas.requestPaint()
  onAccentChanged: canvas.requestPaint()
  onUrgentChanged: canvas.requestPaint()

  width: parent ? parent.width : implicitWidth
  implicitHeight: containerCol.implicitHeight + Style.space(16)
  radius: Style.cornerRadius
  color: Style.normalFillFor(foreground, accent, urgent)
  border.width: Style.normalBorderWidth
  border.color: Style.normalBorderFor(foreground, accent, urgent)

  Column {
    id: containerCol
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.top: parent.top
    anchors.margins: Style.space(8)
    spacing: Style.space(6)

    // Legend row
    Item {
      width: parent.width
      implicitHeight: Math.max(powerPill.implicitHeight, tempPill.implicitHeight)

      Row {
        id: powerPill
        visible: root.showPower
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(5)

        Rectangle {
          width: Style.space(7)
          height: Style.space(7)
          radius: width / 2
          color: root.accent
          anchors.verticalCenter: parent.verticalCenter
        }

        Text {
          textFormat: Text.PlainText
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          text: root.powerStats.hasData
            ? root.powerLegend + " " + Commons.I18n.formatNumber(root.powerStats.current, 1) + "W (max " + Commons.I18n.formatNumber(root.powerStats.max, 1) + "W)"
            : root.powerLegend + " —"
        }
      }

      Row {
        id: tempPill
        visible: root.showTemp
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(5)

        Rectangle {
          width: Style.space(7)
          height: Style.space(7)
          radius: width / 2
          color: root.urgent
          anchors.verticalCenter: parent.verticalCenter
        }

        Text {
          textFormat: Text.PlainText
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          text: root.tempStats.hasData
            ? root.tempLegend + " " + Commons.I18n.formatNumber(root.tempStats.current, 1) + "°C (max " + Commons.I18n.formatNumber(root.tempStats.max, 1) + "°C)"
            : root.tempLegend + " —"
        }
      }
    }

    Item {
      width: parent.width
      height: Style.space(82)

      Canvas {
        id: canvas
        anchors.fill: parent
        renderStrategy: Canvas.Cooperative
        onWidthChanged: requestPaint()
        onHeightChanged: requestPaint()

        onPaint: {
          var ctx = getContext("2d")
          var w = width
          var h = height
          ctx.clearRect(0, 0, w, h)
          if (w <= 4 || h <= 4) return

          // Subtle horizontal gridlines
          ctx.strokeStyle = Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.08)
          ctx.lineWidth = 1
          for (var g = 1; g <= 3; g++) {
            var gy = Math.round((h * g) / 4) + 0.5
            ctx.beginPath()
            ctx.moveTo(0, gy)
            ctx.lineTo(w, gy)
            ctx.stroke()
          }

          var hist = Array.isArray(root.history) ? root.history : []
          if (hist.length < 2) return

          var padY = 4
          var plotH = Math.max(4, h - padY * 2)
          var stepX = w / Math.max(1, hist.length - 1)

          // Power series + limit line
          if (root.showPower && root.powerStats.hasData) {
            var maxP = Math.max(
              isFinite(root.powerLimitW) && root.powerLimitW > 0 ? root.powerLimitW * 1.1 : 0,
              root.powerStats.max !== null ? root.powerStats.max * 1.15 : 0,
              15
            )

            if (isFinite(root.powerLimitW) && root.powerLimitW > 0) {
              var limY = padY + plotH * (1 - Math.max(0, Math.min(1, root.powerLimitW / maxP)))
              ctx.save()
              ctx.strokeStyle = Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.45)
              ctx.lineWidth = 1
              ctx.setLineDash([4, 4])
              ctx.beginPath()
              ctx.moveTo(0, limY)
              ctx.lineTo(w, limY)
              ctx.stroke()
              ctx.restore()
            }

            var pPts = []
            for (var i = 0; i < hist.length; i++) {
              var pw = hist[i].powerW
              if (typeof pw === "number" && isFinite(pw)) {
                var px = i * stepX
                var py = padY + plotH * (1 - Math.max(0, Math.min(1, pw / maxP)))
                pPts.push({ x: px, y: py })
              }
            }

            if (pPts.length >= 2) {
              ctx.beginPath()
              ctx.moveTo(pPts[0].x, h - padY)
              for (var j = 0; j < pPts.length; j++) ctx.lineTo(pPts[j].x, pPts[j].y)
              ctx.lineTo(pPts[pPts.length - 1].x, h - padY)
              ctx.closePath()
              ctx.fillStyle = Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.16)
              ctx.fill()

              ctx.beginPath()
              ctx.moveTo(pPts[0].x, pPts[0].y)
              for (var k = 1; k < pPts.length; k++) ctx.lineTo(pPts[k].x, pPts[k].y)
              ctx.strokeStyle = root.accent
              ctx.lineWidth = 1.8
              ctx.stroke()

              var lastP = pPts[pPts.length - 1]
              ctx.beginPath()
              ctx.arc(lastP.x, lastP.y, 2.8, 0, Math.PI * 2)
              ctx.fillStyle = root.accent
              ctx.fill()
            }
          }

          // Temperature series
          if (root.showTemp && root.tempStats.hasData) {
            var minT = Math.max(20, (root.tempStats.min !== null ? root.tempStats.min : 35) - 10)
            var maxT = Math.max(
              isFinite(root.tempLimitC) && root.tempLimitC > 0 ? root.tempLimitC : 95,
              root.tempStats.max !== null ? root.tempStats.max + 5 : 95,
              minT + 10
            )
            var spanT = Math.max(1, maxT - minT)

            var tPts = []
            for (var ti = 0; ti < hist.length; ti++) {
              var tc = hist[ti].tempC
              if (typeof tc === "number" && isFinite(tc)) {
                var tx = ti * stepX
                var ty = padY + plotH * (1 - Math.max(0, Math.min(1, (tc - minT) / spanT)))
                tPts.push({ x: tx, y: ty })
              }
            }

            if (tPts.length >= 2) {
              ctx.beginPath()
              ctx.moveTo(tPts[0].x, tPts[0].y)
              for (var tk = 1; tk < tPts.length; tk++) ctx.lineTo(tPts[tk].x, tPts[tk].y)
              ctx.strokeStyle = root.urgent
              ctx.lineWidth = 1.6
              ctx.stroke()

              var lastT = tPts[tPts.length - 1]
              ctx.beginPath()
              ctx.arc(lastT.x, lastT.y, 2.5, 0, Math.PI * 2)
              ctx.fillStyle = root.urgent
              ctx.fill()
            }
          }
        }
      }

      Text {
        visible: !root.history || root.history.length < 2
        anchors.centerIn: parent
        textFormat: Text.PlainText
        text: root.waitingText
        color: root.muted
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
      }
    }
  }
}
