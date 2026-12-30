import QtQuick

// On-screen keyboard. It only reports keys; the page decides what they change.
Rectangle {
    id: kb
    property real u: 16
    property bool shift: false
    property string layout: "en"        // en, ru, sym
    property string enter: "Done"
    signal typed(string text)
    signal erase
    signal accepted
    signal dismissed

    readonly property var keys: ({
        en: ["1234567890", "qwertyuiop", "asdfghjkl@", "zxcvbnm._-"],
        ru: ["1234567890ё", "йцукенгшщзх", "фывапролджэ", "ячсмитьбюъ-"],
        sym: ["!@#$%^&*()", "+=/\\|<>[]{}", "\"'`~:;,.?", "№§€£_-–—…"]
    })
    height: u * 45
    color: "#f4f6f5"
    Rectangle { width: parent.width; height: 2; color: "#c9cfcb" }
    MouseArea { anchors.fill: parent }

    component Key: Rectangle {
        id: key
        property string label: ""
        property bool strong: false
        signal tapped
        height: kb.u * 7.6
        radius: kb.u
        color: strong ? (area.pressed ? "#0b0f0d" : "#265c3c") : (area.pressed ? "#0b0f0d" : "white")
        border { width: 2; color: strong ? "#265c3c" : "#c9cfcb" }
        Text { anchors.centerIn: parent; text: key.label; font.pixelSize: kb.u * (key.label.length > 1 ? 2.4 : 3.4); color: key.strong || area.pressed ? "white" : "#0b0f0d" }
        MouseArea { id: area; anchors.fill: parent; onClicked: key.tapped() }
    }

    Column {
        id: col
        anchors { fill: parent; margins: kb.u * 1.4 }
        spacing: kb.u * 0.8
        Repeater {
            model: kb.keys[kb.layout]
            delegate: Row {
                id: line
                readonly property string chars: modelData
                anchors.horizontalCenter: parent.horizontalCenter
                spacing: kb.u * 0.7
                Repeater {
                    model: line.chars.length
                    delegate: Key {
                        readonly property string ch: line.chars.charAt(index)
                        width: (col.width - kb.u * 0.7 * 10) / 11
                        label: kb.shift ? ch.toUpperCase() : ch
                        onTapped: { kb.typed(label); kb.shift = false; }
                    }
                }
            }
        }
        Row {
            anchors.horizontalCenter: parent.horizontalCenter
            spacing: kb.u * 0.7
            Key { width: kb.u * 11; label: "Shift"; strong: kb.shift; onTapped: kb.shift = !kb.shift }
            Key { width: kb.u * 11; label: kb.layout === "sym" ? "abc" : "#+="; onTapped: kb.layout = kb.layout === "sym" ? "en" : "sym" }
            Key { width: kb.u * 8; label: kb.layout === "ru" ? "EN" : "РУ"; onTapped: kb.layout = kb.layout === "ru" ? "en" : "ru" }
            Key { width: kb.u * 23; label: "space"; onTapped: kb.typed(" ") }
            Key { width: kb.u * 12; label: "Delete"; onTapped: kb.erase() }
            Key { width: kb.u * 10; label: "Hide"; onTapped: kb.dismissed() }
            Key { width: kb.u * 16; label: kb.enter; strong: true; onTapped: kb.accepted() }
        }
    }
}
