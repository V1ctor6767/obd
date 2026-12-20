import Foundation
import Network
import OBDCore

/// Adaptadores ELM327 Wi-Fi criam uma rede própria e aceitam uma conexão TCP
/// (em geral 192.168.0.10:35000). O iPhone precisa estar conectado a essa rede.
final class WiFiTransport: OBDTransport, @unchecked Sendable {

    let kind: TransportKind = .wifi
    let displayName: String
    let events: AsyncStream<TransportEvent>

    private let continuation: AsyncStream<TransportEvent>.Continuation
    private let host: String
    private let port: UInt16
    private let queue = DispatchQueue(label: "obd.wifi.transport")

    // Estado tocado somente em `queue`.
    private var connection: NWConnection?
    private var openContinuation: CheckedContinuation<Void, Error>?
    private var finished = false

    init(host: String, port: UInt16) {
        var captured: AsyncStream<TransportEvent>.Continuation!
        self.events = AsyncStream<TransportEvent> { captured = $0 }
        self.continuation = captured
        self.host = host
        self.port = port
        self.displayName = "Adaptador Wi-Fi \(host):\(port)"
    }

    func open() async throws {
        guard let endpointPort = NWEndpoint.Port(rawValue: port), !host.isEmpty else {
            throw OBDError.transport("Endereço ou porta inválidos.")
        }
        let parameters = NWParameters.tcp
        // A rede do adaptador não tem internet; força o uso do Wi-Fi em vez dos dados móveis.
        parameters.requiredInterfaceType = .wifi
        let connection = NWConnection(host: NWEndpoint.Host(host), port: endpointPort, using: parameters)

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                self.connection = connection
                self.openContinuation = continuation
                connection.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.finishOpen(.success(()))
                        self.receive(on: connection)
                    case .waiting(let error):
                        // Sem rota até o adaptador (iPhone fora da rede dele, por exemplo).
                        if self.openContinuation != nil {
                            connection.cancel()
                            self.finishOpen(.failure(OBDError.transport("Sem acesso ao adaptador (\(error.localizedDescription)). Confirme que o iPhone está na rede Wi-Fi do adaptador.")))
                        }
                    case .failed(let error):
                        self.finishOpen(.failure(OBDError.transport(error.localizedDescription)))
                        self.finish(reason: error.localizedDescription, notify: true)
                    case .cancelled:
                        self.finishOpen(.failure(OBDError.transport("Conexão cancelada.")))
                        self.finish(reason: nil, notify: true)
                    default:
                        break
                    }
                }
                connection.start(queue: self.queue)
                self.queue.asyncAfter(deadline: .now() + 10) {
                    guard self.openContinuation != nil else { return }
                    connection.cancel()
                    self.finishOpen(.failure(OBDError.transport("O adaptador Wi-Fi não respondeu.")))
                }
            }
        }
    }

    func write(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                guard let connection = self.connection, !self.finished else {
                    continuation.resume(throwing: OBDError.notConnected)
                    return
                }
                connection.send(content: data, completion: .contentProcessed { error in
                    if let error {
                        continuation.resume(throwing: OBDError.transport(error.localizedDescription))
                    } else {
                        continuation.resume()
                    }
                })
            }
        }
    }

    func close() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                self.finish(reason: nil, notify: false)
                self.connection?.cancel()
                continuation.resume()
            }
        }
    }

    private func receive(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.continuation.yield(.data(data))
            }
            if let error {
                self.finish(reason: error.localizedDescription, notify: true)
                return
            }
            if isComplete {
                self.finish(reason: "O adaptador encerrou a conexão.", notify: true)
                return
            }
            self.receive(on: connection)
        }
    }

    private func finishOpen(_ result: Result<Void, Error>) {
        guard let continuation = openContinuation else { return }
        openContinuation = nil
        continuation.resume(with: result)
    }

    private func finish(reason: String?, notify: Bool) {
        guard !finished else { return }
        finished = true
        if notify { continuation.yield(.disconnected(reason)) }
        continuation.finish()
    }
}
