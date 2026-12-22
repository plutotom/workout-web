import GrayedCore
import SwiftUI

struct PlacesView: View {
    @Environment(AppContainer.self) private var container
    @State private var addingGym = false

    var body: some View {
        List {
            if container.places.isEmpty {
                Text("Add a gym to keep separate weight suggestions for each location and machine.")
                    .foregroundStyle(.secondary)
            }
            ForEach(container.places.filter { $0.archivedAt == nil && $0.deletedAt == nil }) { place in
                NavigationLink {
                    GymDetailView(placeId: place.id)
                } label: {
                    LabeledContent(place.name, value: place.isDefault ? "Default" : "")
                        .frame(minHeight: 44)
                }
            }
            Button("Add Gym", systemImage: "plus") {
                addingGym = true
            }
            .frame(minHeight: 44)
        }
        .liftForm()
        .navigationTitle("Gyms")
        .sheet(isPresented: $addingGym) {
            PlaceNameEditor(title: "Add Gym", name: "", isDefault: container.places.isEmpty) { name, isDefault in
                try container.savePlace(id: nil, name: name, isDefault: isDefault)
            }
        }
    }
}

private struct GymDetailView: View {
    @Environment(AppContainer.self) private var container
    let placeId: String

    @State private var editingGym = false
    @State private var addingMachine = false
    @State private var editingMachine: Machine?

    private var place: Place? {
        container.places.first { $0.id == placeId && $0.archivedAt == nil && $0.deletedAt == nil }
    }

    private var machines: [Machine] {
        container.machines.filter {
            $0.placeId == placeId && $0.archivedAt == nil && $0.deletedAt == nil
        }
    }

    var body: some View {
        List {
            if let place {
                Section {
                    Button("Edit Gym") { editingGym = true }
                        .frame(minHeight: 44)
                    if place.isDefault {
                        Label("Default Gym", systemImage: "checkmark.circle")
                    }
                }
                Section {
                    ForEach(machines) { machine in
                        Button { editingMachine = machine } label: {
                            VStack(alignment: .leading) {
                                Text(machine.name)
                                if let lift = machine.exerciseId {
                                    Text(container.name(for: lift)).font(.caption).foregroundStyle(.secondary)
                                } else if container.legacyMachineLifts[machine.id] == nil {
                                    Text("Unassigned").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .frame(minHeight: 44)
                        }
                    }
                    Button("Add Machine", systemImage: "plus") {
                        addingMachine = true
                    }
                    .frame(minHeight: 44)
                } header: {
                    Text("Machines")
                } footer: {
                    Text("Link unassigned machines from the machine menu on a workout exercise.")
                }
            } else {
                ContentUnavailableView("Gym Unavailable", systemImage: "building.2")
            }
        }
        .liftForm()
        .navigationTitle(place?.name ?? "Gym")
        .sheet(isPresented: $editingGym) {
            if let place {
                PlaceNameEditor(title: "Edit Gym", name: place.name, isDefault: place.isDefault) {
                    name, isDefault in
                    try container.savePlace(id: placeId, name: name, isDefault: isDefault)
                }
            }
        }
        .sheet(isPresented: $addingMachine) {
            machineEditor(nil)
        }
        .sheet(item: $editingMachine) { machine in
            machineEditor(machine)
        }
    }

    private func machineEditor(_ machine: Machine?) -> some View {
        PlaceNameEditor(
            title: machine == nil ? "Add Machine" : "Rename Machine",
            name: machine?.name ?? ""
        ) { name, _ in
            try container.saveMachine(id: machine?.id, placeId: placeId, name: name)
        }
    }
}

struct PlaceNameEditor: View {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var name: String
    @State private var isDefault: Bool
    @State private var saveError: String?

    private let title: String
    private let initialDefault: Bool?
    private let onSave: (String, Bool) throws -> Void

    init(
        title: String,
        name: String,
        isDefault: Bool? = nil,
        onSave: @escaping (String, Bool) throws -> Void
    ) {
        self.title = title
        self.initialDefault = isDefault
        self.onSave = onSave
        _name = State(initialValue: name)
        _isDefault = State(initialValue: isDefault ?? false)
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField(initialDefault == nil ? "Machine name" : "Gym name", text: $name)
                    .focused($focused)
                    .textInputAutocapitalization(.words)
                    .frame(minHeight: 44)
                    .submitLabel(.done)
                    .onSubmit(save)
                if initialDefault != nil {
                    Toggle("Use for new workouts", isOn: $isDefault)
                        .frame(minHeight: 44)
                }
                if let saveError {
                    Text(saveError)
                        .foregroundStyle(.red)
                }
            }
            .onAppear { focused = true }
            .liftForm()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                ActionBar {
                    PrimaryAction("Save", action: save)
                        .disabled(trimmedName.isEmpty)
                }
            }
        }
    }

    private func save() {
        guard !trimmedName.isEmpty else { return }
        do {
            try onSave(trimmedName, isDefault)
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}
