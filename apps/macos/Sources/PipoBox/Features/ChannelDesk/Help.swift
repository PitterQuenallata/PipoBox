import SwiftUI

/// Hoja con todos los atajos (?).
struct HelpSheet: View {
    @Environment(DeskModel.self) var model
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Atajos").font(.title3.weight(.semibold))
            HStack(alignment: .top, spacing: 26) {
                ForEach(Shortcut.table, id: \.0) { title, rows in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(title).font(.headline).foregroundStyle(Color.goldInk)
                        ForEach(rows, id: \.0) { keys, what in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(keys).font(.system(size: 12, weight: .semibold))
                                Text(what).font(.system(size: 12)).foregroundStyle(Color.soft)
                            }.fixedSize(horizontal: false, vertical: true)
                        }
                    }.frame(width: 215, alignment: .leading)
                }
            }
            HStack { Spacer(); Button("Cerrar") { model.showHelp = false }.buttonStyle(GoldButtonStyle()).keyboardShortcut(.defaultAction) }
        }.padding(22)
    }
}
