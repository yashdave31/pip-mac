import SwiftUI

/// Advanced > Languages: find and add the languages you speak on calls. Automatic mode uses them to pick a model for each call.
struct LanguagesSection: View {
    @Binding var languages: [String]
    @Binding var indic: String
    @Binding var hindiScript: String
    @State private var query = ""

    private var needsMore: Bool { languages.contains { !SpeechModels.parakeetLanguages.contains($0) } }
    private var matches: [(code: String, name: String)] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return [] }
        return SpeechModels.languages.filter { !languages.contains($0.code) && ($0.name.lowercased().contains(q) || $0.code == q) }.prefix(6).map { $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Languages").font(.system(size: 13, weight: .semibold))
            Text("Add the languages you speak on calls. Automatic picks the right model for each call. With only English, nothing extra is downloaded or run.")
                .font(.system(size: 11.5)).foregroundColor(Theme.soft).fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 0) {
                ForEach(languages, id: \.self) { code in
                    HStack(spacing: 10) {
                        Text(SpeechModels.languageName(code)).font(.system(size: 13, weight: .medium))
                        Text(SpeechModels.engineFor(code)).font(.system(size: 11.5)).foregroundColor(Theme.soft)
                        Spacer()
                        Button { languages.removeAll { $0 == code } } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain).foregroundColor(Theme.soft).help("Remove \(SpeechModels.languageName(code))")
                            .accessibilityLabel("Remove \(SpeechModels.languageName(code))")
                    }.padding(.vertical, 8)
                    Rectangle().fill(Theme.line2).frame(height: 1)
                }
            }.padding(.top, 4)

            TextField("Find a language to add", text: $query).fieldBox().padding(.top, 4)
            ForEach(matches, id: \.code) { m in
                Button {
                    languages.append(m.code); query = ""
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "plus.circle.fill").foregroundColor(Theme.green)
                        Text(m.name).font(.system(size: 13, weight: .medium))
                        Text(SpeechModels.engineFor(m.code)).font(.system(size: 11.5)).foregroundColor(Theme.soft)
                        Spacer()
                    }.contentShape(Rectangle()).padding(.vertical, 5)
                }.buttonStyle(.plain)
            }
            if !query.isEmpty && matches.isEmpty { Text("No match. Try another spelling.").font(.system(size: 11.5)).foregroundColor(Theme.soft) }

            if languages.contains("hi") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Write Hindi in").font(.system(size: 12.5, weight: .semibold))
                    Segmented(options: [("devanagari", "हिंदी (Devanagari)"), ("latin", "Latin letters")], selection: $hindiScript).frame(maxWidth: 320)
                    Text(hindiScript == "latin" ? "Hinglish, like \"aaj meeting hoga\"." : "Hindi in Devanagari, English words stay English, like \"आज meeting होगी\".")
                        .font(.system(size: 11.5)).foregroundColor(Theme.soft)
                }.padding(.top, 8)
            }
            if needsMore {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Model for languages Parakeet can't do").font(.system(size: 12.5, weight: .semibold))
                    Picker("", selection: $indic) {
                        ForEach(SpeechModels.indicChoices) { Text("\($0.name)  (\($0.size))").tag($0.id) }
                    }.labelsHidden().frame(maxWidth: 360, alignment: .leading)
                    Text(SpeechModels.indicChoices.first { $0.id == indic }?.detail ?? "")
                        .font(.system(size: 11.5)).foregroundColor(Theme.soft)
                    Text("Save, then press Download under Speech model to fetch what these languages need.")
                        .font(.system(size: 11.5)).foregroundColor(Theme.soft).fixedSize(horizontal: false, vertical: true)
                }.padding(.top, 8)
            }
        }.padding(.vertical, 13)
    }
}
