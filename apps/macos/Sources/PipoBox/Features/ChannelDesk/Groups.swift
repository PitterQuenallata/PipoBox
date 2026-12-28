import SwiftUI

/// Menú de grupo de un canal. Si el canal está entre los elegidos, mueve a todos ellos.
struct GroupMenu: View {
    let model: DeskModel, track: Track
    var body: some View {
        let ids = model.selected.contains(track.id) ? model.selected : [track.id]
        Menu(ids.count == 1 ? "Mover a grupo" : "Mover \(ids.count) canales a grupo") {
            ForEach(model.groups) { g in Button(g.name) { model.assign(ids, to: g.id) } }
            Button("Sin grupo") { model.assign(ids, to: ChannelGroup.none) }
            Divider()
            Button("Nuevo grupo con los elegidos…") { model.naming = ids }
        }
    }
}

struct NewGroupAlert: ViewModifier {
    @Environment(DeskModel.self) var model
    @State private var name = ""
    func body(content: Content) -> some View {
        content.alert("Nuevo grupo", isPresented: Binding { model.naming != nil } set: { if !$0 { model.naming = nil; name = "" } }) {
            TextField("Nombre del grupo", text: $name)
            Button("Crear") { model.addGroup(name, moving: model.naming ?? []) }
            Button("Cancelar", role: .cancel) {}
        } message: { Text(model.naming?.count == 1 ? "Con 1 canal." : "Con \(model.naming?.count ?? 0) canales.") }
    }
}

/// Crear, nombrar, colorear, ordenar y borrar grupos.
struct GroupsPanel: View {
    @Environment(DeskModel.self) var model
    @State private var name = ""
    @FocusState private var writing: Bool // al abrir se escribe el grupo nuevo, no se pisa el primero
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Grupos").font(.headline)
            ScrollView {
                VStack(spacing: 12) { ForEach(model.groups) { GroupRow(group: $0) } }.padding(.vertical, 2)
            }.frame(height: min(380, CGFloat(model.groups.count) * 86))
            Divider()
            HStack {
                TextField("Nombre del grupo nuevo", text: $name).textFieldStyle(.roundedBorder).focused($writing).onSubmit { create([]) }
                Button("Crear") { create([]) }.disabled(empty)
            }
            Button("Nuevo grupo con los elegidos (\(model.selected.count))") { create(model.selected) }.disabled(empty)
        }
        .buttonStyle(QuietButtonStyle()).padding(16).frame(width: 340)
        .defaultFocus($writing, true)
    }
    private var empty: Bool { name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private func create(_ ids: Set<Int>) { if model.addGroup(name, moving: ids) != nil { name = "" } }
}

private struct GroupRow: View {
    @Environment(DeskModel.self) var model
    let group: ChannelGroup
    @State private var draft = ""
    @FocusState private var editing: Bool
    var body: some View {
        let n = model.members(group.id).count
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                TextField("Nombre", text: $draft).textFieldStyle(.roundedBorder).focused($editing)
                    .onSubmit(commit).onChange(of: editing) { if !editing { commit() } }
                Button { model.moveGroup(group.id, by: -1) } label: { Image(systemName: "chevron.up") }
                    .disabled(model.groups.first?.id == group.id).accessibilityLabel("Subir \(group.name)").help("Subir")
                Button { model.moveGroup(group.id, by: 1) } label: { Image(systemName: "chevron.down") }
                    .disabled(model.groups.last?.id == group.id).accessibilityLabel("Bajar \(group.name)").help("Bajar")
                Button { model.removeGroup(group.id) } label: { Image(systemName: "trash") }
                    .accessibilityLabel("Borrar \(group.name)").help("Borrar: sus canales quedan sin grupo")
            }
            HStack(spacing: 4) {
                ForEach(ChannelGroup.palette, id: \.hex) { c in
                    Button { model.colorGroup(group.id, c.hex) } label: {
                        Circle().fill(Color(hex: c.hex)).frame(width: 13, height: 13)
                            .padding(2).overlay(Circle().strokeBorder(Color.text, lineWidth: group.hex == c.hex ? 1.5 : 0)).contentShape(Circle())
                    }.buttonStyle(.plain).accessibilityLabel("Color \(c.name)").accessibilityAddTraits(group.hex == c.hex ? .isSelected : [])
                }
                Spacer()
            }
            HStack {
                Text(n == 1 ? "1 canal" : "\(n) canales").font(.system(size: 11)).foregroundStyle(Color.soft)
                Spacer()
                Button("Mover elegidos aquí") { model.assign(model.selected, to: group.id) }.buttonStyle(.borderless).font(.system(size: 11))
            }
        }
        .onAppear { draft = group.name }.onChange(of: group.name) { draft = group.name }
        .onDisappear(perform: commit)
    }
    /// Un nombre vacío no vale: vuelve el anterior.
    private func commit() {
        if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { draft = group.name } else if draft != group.name { model.renameGroup(group.id, draft) }
    }
}
