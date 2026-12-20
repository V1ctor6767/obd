import OBDCore
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @AppStorage(Prefs.autoReconnect) private var autoReconnect = true
    @AppStorage(Prefs.keepAwake) private var keepAwake = true
    @AppStorage(Prefs.commandGapMs) private var commandGapMs = Prefs.defaultCommandGapMs
    @AppStorage(Prefs.slowTiming) private var slowTiming = false

    var body: some View {
        NavigationStack {
            Form {
                vehicleSection
                ecuSection
                vehiclesSection
                connectionSection
                Section("Limitações") {
                    Text(limitationsText).font(.footnote)
                    Text("Compatibilidade com o Corsa Classic 2014: ainda não confirmada em veículo real. O app detecta o protocolo e os sensores no momento da conexão e só mostra o que a ECU responder.")
                        .font(.footnote)
                }
                Section("Segurança") {
                    Text("Este app só lê dados. O único comando que altera algo na ECU é a limpeza de falhas, executada apenas com a sua confirmação. Nenhum comando proprietário, de programação ou de ajuste é enviado.")
                        .font(.footnote)
                    Text("Não opere o app enquanto dirige.").font(.footnote)
                }
            }
            .navigationTitle("Configurações")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { dismiss() }
                }
            }
        }
    }

    private var vehicleSection: some View {
        Section {
            TextField("Marca", text: $model.vehicle.make)
            TextField("Modelo", text: $model.vehicle.model)
            TextField("Ano", value: $model.vehicle.year, format: .number.grouping(.never))
                .keyboardType(.numberPad)
            TextField("Motorização", text: $model.vehicle.engine)
            TextField("Versão", text: $model.vehicle.trim)
            TextField("Cilindrada (litros)", value: $model.vehicle.displacementLiters, format: .number)
                .keyboardType(.decimalPad)
            Toggle("Veículo flex", isOn: $model.vehicle.isFlexFuel)
            Picker("Combustível no tanque", selection: $model.vehicle.fuelInUse) {
                ForEach(FuelKind.allCases, id: \.self) { kind in
                    Text(kind.label).tag(kind)
                }
            }
            if !model.vehicle.vinIsFromECU {
                TextField("VIN (chassi)", text: Binding(
                    get: { model.vehicle.vin ?? "" },
                    set: { model.vehicle.vin = $0.isEmpty ? nil : $0.uppercased() }))
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
            }
            TextField("Anotações", text: $model.vehicle.userNotes, axis: .vertical)
        } header: {
            Text("Veículo")
        } footer: {
            Text("Estes dados são informados por você e servem para identificar o veículo nos relatórios. A cilindrada e o combustível são usados somente na estimativa de consumo.")
        }
    }

    private var ecuSection: some View {
        Section {
            InfoRow(label: "VIN", value: model.vehicle.vinIsFromECU ? (model.vehicle.vin ?? "—") : "Não informado pela ECU")
            InfoRow(label: "Protocolo", value: model.vehicle.detectedProtocol ?? "Ainda não detectado")
            InfoRow(label: "Nome da central", value: model.vehicle.ecuName ?? "Não informado pela ECU")
            InfoRow(label: "Calibração", value: model.vehicle.calibrationID ?? "Não informada pela ECU")
        } header: {
            Text("Informado pela ECU")
        } footer: {
            Text("Preenchido somente com o que o veículo responder. Muitas centrais não fornecem VIN, nome ou calibração pelo OBD2 genérico.")
        }
    }

    private var vehiclesSection: some View {
        Section("Veículos cadastrados") {
            ForEach(model.vehicles) { profile in
                Button {
                    model.select(profile)
                } label: {
                    HStack {
                        Text(profile.title).foregroundStyle(.primary)
                        Spacer()
                        if profile.id == model.vehicle.id {
                            Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                        }
                    }
                }
                .swipeActions {
                    if model.vehicles.count > 1 {
                        Button("Excluir", role: .destructive) { model.deleteVehicle(profile) }
                    }
                }
            }
            Button {
                model.addVehicle()
            } label: {
                Label("Adicionar veículo", systemImage: "plus")
            }
        }
    }

    private var connectionSection: some View {
        Section {
            Toggle("Reconectar automaticamente", isOn: $autoReconnect)
            Toggle("Manter a tela ligada enquanto conectado", isOn: $keepAwake)
            Stepper(value: $commandGapMs, in: 20...500, step: 20) {
                InfoRow(label: "Pausa entre consultas", value: "\(commandGapMs) ms")
            }
            Toggle("Temporização lenta (centrais lentas)", isOn: $slowTiming)
            NavigationLink {
                CommunicationLogView()
            } label: {
                Label("Registro da comunicação", systemImage: "list.bullet.rectangle")
            }
        } header: {
            Text("Conexão")
        } footer: {
            Text("Aumente a pausa ou ative a temporização lenta se aparecerem muitos sensores \"Sem resposta\". O app também passa sozinho à temporização lenta quando precisa restabelecer a comunicação mais de uma vez. As alterações valem a partir da próxima conexão.")
        }
    }
}
