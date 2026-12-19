import Foundation

enum TelemetryWirePowerState: String, Codable, Equatable {
  case missing
  case fresh
  case stale
  case reset
}

struct TelemetryWirePower: Codable, Equatable {
  let registryTimestamp: UInt64?
  let watts: Double?
  let state: TelemetryWirePowerState
}

struct TelemetryWireTemperatures: Codable, Equatable {
  let batteryC: Double?
  let batteryMaxC: Double?
  let cpuC: Double?
  let cpuMaxC: Double?

  init(
    batteryC: Double? = nil,
    batteryMaxC: Double? = nil,
    cpuC: Double? = nil,
    cpuMaxC: Double? = nil
  ) {
    self.batteryC = batteryC
    self.batteryMaxC = batteryMaxC
    self.cpuC = cpuC
    self.cpuMaxC = cpuMaxC
  }
}

struct TelemetryWireProcess: Codable, Equatable {
  let pid: Int32
  let startIdentity: UInt64
  let displayName: String
  let cpuPercent: Double
  let residentBytes: UInt64
}

struct TelemetryWireSample: Codable, Equatable {
  let wallTimeUnixMilliseconds: Int64
  let continuousNanoseconds: UInt64
  let source: String
  let power: TelemetryWirePower
  let batteryPowerWatts: Double?
  let batteryCurrentMilliamps: Double?
  let gapBeforeNanoseconds: UInt64
  let temperatures: TelemetryWireTemperatures
  let processes: [TelemetryWireProcess]

  init(
    wallTimeUnixMilliseconds: Int64 = 0,
    continuousNanoseconds: UInt64,
    source: String = "unknown",
    power: TelemetryWirePower,
    batteryPowerWatts: Double? = nil,
    batteryCurrentMilliamps: Double? = nil,
    gapBeforeNanoseconds: UInt64 = 0,
    temperatures: TelemetryWireTemperatures,
    processes: [TelemetryWireProcess]
  ) {
    self.wallTimeUnixMilliseconds = wallTimeUnixMilliseconds
    self.continuousNanoseconds = continuousNanoseconds
    self.source = source
    self.power = power
    self.batteryPowerWatts = batteryPowerWatts
    self.batteryCurrentMilliamps = batteryCurrentMilliamps
    self.gapBeforeNanoseconds = gapBeforeNanoseconds
    self.temperatures = temperatures
    self.processes = processes
  }
}

struct TelemetryWireSequencedSample: Codable, Equatable {
  let sequence: UInt64
  let sample: TelemetryWireSample
}

struct TelemetryWireSnapshot: Equatable {
  let generation: UInt64
  let samples: [TelemetryWireSequencedSample]
}

struct TelemetryPageRequest: Codable, Equatable {
  let generation: UInt64?
  let afterSequence: UInt64?
  let limit: UInt16
}

struct TelemetryPageResponse: Codable, Equatable {
  let generation: UInt64
  let reset: Bool
  let samples: [TelemetryWireSequencedSample]
  let hasMore: Bool
  var agentVersion: String? = nil
}

enum TelemetryWireError: Error, Equatable {
  case invalidLimit
  case invalidPageSize
  case malformedPayload
  case requestTooLarge
  case responseTooLarge
}

enum TelemetryWire {
  static let maximumPageLimit: UInt16 = 256
  static let maximumRequestBytes = 1_024
  static let maximumResponseBytes = 2 * 1_024 * 1_024
}

enum TelemetryWireCodec {
  static func encodeRequest(_ request: TelemetryPageRequest) throws -> Data {
    try validate(request)
    let payload = try encode(request)
    guard payload.count <= TelemetryWire.maximumRequestBytes else {
      throw TelemetryWireError.requestTooLarge
    }
    return payload
  }

  static func decodeRequest(_ payload: Data) throws -> TelemetryPageRequest {
    guard payload.count <= TelemetryWire.maximumRequestBytes else {
      throw TelemetryWireError.requestTooLarge
    }
    do {
      let object = try PropertyListSerialization.propertyList(
        from: payload,
        options: [],
        format: nil)
      guard let dictionary = object as? [String: Any],
        Set(dictionary.keys).isSubset(of: ["generation", "afterSequence", "limit"])
      else {
        throw TelemetryWireError.malformedPayload
      }
      let request = try PropertyListDecoder().decode(TelemetryPageRequest.self, from: payload)
      try validate(request)
      return request
    } catch let error as TelemetryWireError {
      throw error
    } catch {
      throw TelemetryWireError.malformedPayload
    }
  }

  static func encodeResponse(_ response: TelemetryPageResponse) throws -> Data {
    try validate(response)
    let payload = try encode(response)
    guard payload.count <= TelemetryWire.maximumResponseBytes else {
      throw TelemetryWireError.responseTooLarge
    }
    return payload
  }

  static func decodeResponse(_ payload: Data) throws -> TelemetryPageResponse {
    guard payload.count <= TelemetryWire.maximumResponseBytes else {
      throw TelemetryWireError.responseTooLarge
    }
    do {
      let response = try PropertyListDecoder().decode(TelemetryPageResponse.self, from: payload)
      try validate(response)
      return response
    } catch let error as TelemetryWireError {
      throw error
    } catch {
      throw TelemetryWireError.malformedPayload
    }
  }

  private static func encode<T: Encodable>(_ value: T) throws -> Data {
    do {
      let encoder = PropertyListEncoder()
      encoder.outputFormat = .binary
      return try encoder.encode(value)
    } catch {
      throw TelemetryWireError.malformedPayload
    }
  }

  private static func validate(_ request: TelemetryPageRequest) throws {
    guard request.limit > 0, request.limit <= TelemetryWire.maximumPageLimit else {
      throw TelemetryWireError.invalidLimit
    }
  }

  private static func validate(_ response: TelemetryPageResponse) throws {
    if let version = response.agentVersion {
      guard version.utf8.count <= 16,
        version.range(of: #"^[0-9]+(?:\.[0-9]+){1,2}\z"#, options: .regularExpression) != nil
      else { throw TelemetryWireError.malformedPayload }
    }
    guard response.samples.count <= Int(TelemetryWire.maximumPageLimit) else {
      throw TelemetryWireError.invalidPageSize
    }
  }
}

enum TelemetryPageAssembler {
  static func makePage(
    snapshot: TelemetryWireSnapshot,
    request: TelemetryPageRequest
  ) throws -> TelemetryPageResponse {
    guard request.limit > 0, request.limit <= TelemetryWire.maximumPageLimit else {
      throw TelemetryWireError.invalidLimit
    }

    let generationReset = request.generation == nil || request.generation != snapshot.generation
    let evictionReset: Bool
    if !generationReset,
      let afterSequence = request.afterSequence,
      let oldest = snapshot.samples.first?.sequence
    {
      evictionReset = afterSequence < oldest && oldest - afterSequence > 1
    } else {
      evictionReset = false
    }
    let reset = generationReset || evictionReset || request.afterSequence == nil

    let candidates: [TelemetryWireSequencedSample]
    if reset {
      candidates = snapshot.samples
    } else if let afterSequence = request.afterSequence {
      candidates = snapshot.samples.filter { $0.sequence > afterSequence }
    } else {
      candidates = snapshot.samples
    }
    let page = Array(candidates.prefix(Int(request.limit)))
    return TelemetryPageResponse(
      generation: snapshot.generation,
      reset: reset,
      samples: page,
      hasMore: candidates.count > page.count)
  }
}
