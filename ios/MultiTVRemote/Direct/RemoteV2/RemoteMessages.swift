//  RemoteMessages.swift — traduction fidèle de `remote/remotemessage.proto`
//  (paquet `androidtv-remote`, éprouvé contre du vrai matériel).
//
//  Les numéros de champ sont recopiés du .proto. Un numéro faux ne provoque
//  aucune erreur visible : la TV ignore simplement le champ. Le symptôme est
//  une touche sans effet ou un volume qui n'arrive jamais — impossible à
//  diagnostiquer sans relire le .proto. Ne pas les « ranger ».
//
//  Déroulé de la session, sur le port 6466 en TLS avec certificat client :
//
//      TV   → RemoteConfigure       nous → RemoteConfigure   (session prête)
//      TV   → RemoteSetActive       nous → RemoteSetActive(622)
//      TV   → RemotePingRequest     nous → RemotePingResponse(val1)
//      TV   → RemoteSetVolumeLevel  (niveau, maximum, muet) — source `events`
//      TV   → RemoteImeKeyInject    (application au premier plan)
//      TV   → RemoteStart           (allumée / éteinte)
//      nous → RemoteKeyInject       (code de touche + direction)
//
//  Le ping arrive toutes les 5 secondes et DOIT être renvoyé : sans réponse la
//  TV coupe la connexion, et l'app croit à une TV éteinte.
//
//  Rappel de DIRECT-MODE.md : `RemoteSetVolumeLevel` alimente la source de mute
//  `events`, qui vient APRÈS `volume` et `device` (adb). Un événement de volume
//  ne remplace jamais une relecture ; il ne fait que rafraîchir l'affichage.
//
//  Ce fichier ne connaît ni le réseau ni l'interface : il se compile seul.

import Foundation

// MARK: - Énumérations

/// `RemoteDirection` du .proto. Un appui court se déclare `short` — et non
/// `startLong` puis `endLong`, qui servent aux appuis maintenus.
nonisolated enum RemoteDirection: Int32, Sendable {
    case unknown = 0
    case startLong = 1
    case endLong = 2
    case short = 3
}

// MARK: - Messages envoyés

/// `RemoteDeviceInfo` — model = 1, vendor = 2, unknown1 = 3, unknown2 = 4,
/// package_name = 5, app_version = 6.
///
/// Les champs « unknown » portent ce nom dans le .proto de référence : leur
/// rôle exact n'est pas documenté, mais les valeurs 1 et "1" sont celles qui
/// fonctionnent contre du vrai matériel. Ne pas les mettre à zéro : en proto3
/// une valeur par défaut n'est pas transmise du tout.
nonisolated struct RemoteDeviceInfo: Sendable, Equatable {
    var model: String
    var vendor: String
    var unknown1: Int32
    var unknown2: String
    var packageName: String
    var appVersion: String

    init(
        model: String,
        vendor: String,
        unknown1: Int32 = 1,
        unknown2: String = "1",
        packageName: String = "multi-tv-remote",
        appVersion: String = "1.0.0"
    ) {
        self.model = model
        self.vendor = vendor
        self.unknown1 = unknown1
        self.unknown2 = unknown2
        self.packageName = packageName
        self.appVersion = appVersion
    }

    func encode(into writer: inout ProtobufWriter) {
        writer.string(1, model)
        writer.string(2, vendor)
        writer.int32(3, unknown1)
        writer.string(4, unknown2)
        writer.string(5, packageName)
        writer.string(6, appVersion)
    }

    init(from reader: ProtobufReader) {
        model = reader.string(1) ?? ""
        vendor = reader.string(2) ?? ""
        unknown1 = reader.int32(3) ?? 0
        unknown2 = reader.string(4) ?? ""
        packageName = reader.string(5) ?? ""
        appVersion = reader.string(6) ?? ""
    }
}

/// `RemoteConfigure` — code1 = 1, device_info = 2.
nonisolated struct RemoteConfigure: Sendable, Equatable {
    /// 622 : valeur utilisée par l'implémentation de référence, reprise telle
    /// quelle. Sa signification n'est pas documentée ; la changer n'apporte
    /// rien et risque un refus de session.
    static let referenceCode: Int32 = 622

    var code1: Int32
    var deviceInfo: RemoteDeviceInfo

    init(code1: Int32 = RemoteConfigure.referenceCode, deviceInfo: RemoteDeviceInfo) {
        self.code1 = code1
        self.deviceInfo = deviceInfo
    }

    func encode(into writer: inout ProtobufWriter) {
        writer.int32(1, code1)
        writer.message(2) { deviceInfo.encode(into: &$0) }
    }

    init(from reader: ProtobufReader) throws {
        code1 = reader.int32(1) ?? 0
        deviceInfo = try reader.message(2).map(RemoteDeviceInfo.init(from:))
            ?? RemoteDeviceInfo(model: "", vendor: "", unknown1: 0, unknown2: "", packageName: "", appVersion: "")
    }
}

/// `RemoteSetActive` — active = 1.
nonisolated struct RemoteSetActive: Sendable, Equatable {
    var active: Int32

    init(active: Int32 = RemoteConfigure.referenceCode) { self.active = active }

    func encode(into writer: inout ProtobufWriter) {
        writer.int32(1, active)
    }

    init(from reader: ProtobufReader) {
        active = reader.int32(1) ?? 0
    }
}

/// `RemoteKeyInject` — key_code = 1, direction = 2.
nonisolated struct RemoteKeyInject: Sendable, Equatable {
    /// Le .proto type ce champ en `RemoteKeyCode`, une énumération de plus de
    /// 300 valeurs. On garde l'entier : la table `AndroidKeyCode` ne retient
    /// que les touches réellement utilisées, et un code reçu hors de cette
    /// table doit rester lisible plutôt que de faire échouer le décodage.
    var keyCode: Int32
    var direction: RemoteDirection

    init(keyCode: Int32, direction: RemoteDirection = .short) {
        self.keyCode = keyCode
        self.direction = direction
    }

    init(_ key: AndroidKeyCode, direction: RemoteDirection = .short) {
        self.init(keyCode: key.rawValue, direction: direction)
    }

    func encode(into writer: inout ProtobufWriter) {
        writer.int32(1, keyCode)
        writer.int32(2, direction.rawValue)
    }

    init(from reader: ProtobufReader) {
        keyCode = reader.int32(1) ?? 0
        direction = RemoteDirection(rawValue: reader.int32(2) ?? 0) ?? .unknown
    }
}

/// `RemotePingRequest` — val1 = 1, val2 = 2. Émis par la TV.
nonisolated struct RemotePingRequest: Sendable, Equatable {
    var val1: Int32
    var val2: Int32

    init(val1: Int32, val2: Int32 = 0) {
        self.val1 = val1
        self.val2 = val2
    }

    func encode(into writer: inout ProtobufWriter) {
        writer.int32(1, val1)
        writer.int32(2, val2)
    }

    init(from reader: ProtobufReader) {
        val1 = reader.int32(1) ?? 0
        val2 = reader.int32(2) ?? 0
    }
}

/// `RemotePingResponse` — val1 = 1. La valeur renvoyée est celle reçue : c'est
/// un écho, pas un compteur que l'on tiendrait de notre côté.
nonisolated struct RemotePingResponse: Sendable, Equatable {
    var val1: Int32

    init(val1: Int32) { self.val1 = val1 }

    func encode(into writer: inout ProtobufWriter) {
        writer.int32(1, val1)
    }

    init(from reader: ProtobufReader) {
        val1 = reader.int32(1) ?? 0
    }
}

// MARK: - Messages reçus

/// `RemoteTextFieldStatus` — counter_field = 1, value = 2, start = 3, end = 4,
/// int5 = 5, label = 6.
nonisolated struct RemoteTextFieldStatus: Sendable, Equatable {
    var counterField: Int32
    var value: String
    var start: Int32
    var end: Int32
    var int5: Int32
    var label: String

    init(
        counterField: Int32 = 0,
        value: String = "",
        start: Int32 = 0,
        end: Int32 = 0,
        int5: Int32 = 0,
        label: String = ""
    ) {
        self.counterField = counterField
        self.value = value
        self.start = start
        self.end = end
        self.int5 = int5
        self.label = label
    }

    func encode(into writer: inout ProtobufWriter) {
        writer.int32(1, counterField)
        writer.string(2, value)
        writer.int32(3, start)
        writer.int32(4, end)
        writer.int32(5, int5)
        writer.string(6, label)
    }

    init(from reader: ProtobufReader) {
        counterField = reader.int32(1) ?? 0
        value = reader.string(2) ?? ""
        start = reader.int32(3) ?? 0
        end = reader.int32(4) ?? 0
        int5 = reader.int32(5) ?? 0
        label = reader.string(6) ?? ""
    }
}

/// `RemoteAppInfo` — counter = 1, int2 = 2, int3 = 3, int4 = 4 (chaîne),
/// int7 = 7, int8 = 8, label = 10, app_package = 12, int13 = 13.
///
/// Les numéros sautent (pas de 5, 6, 9, 11) : c'est le .proto de référence qui
/// est ainsi, pas une omission. `app_package` porte bien le numéro **12**.
nonisolated struct RemoteAppInfo: Sendable, Equatable {
    var counter: Int32
    var int2: Int32
    var int3: Int32
    var int4: String
    var int7: Int32
    var int8: Int32
    var label: String
    /// Le nom de paquet Android de l'application au premier plan
    /// (`com.google.android.youtube.tv`, …). C'est la source du champ `app`.
    var appPackage: String
    var int13: Int32

    init(
        counter: Int32 = 0,
        int2: Int32 = 0,
        int3: Int32 = 0,
        int4: String = "",
        int7: Int32 = 0,
        int8: Int32 = 0,
        label: String = "",
        appPackage: String = "",
        int13: Int32 = 0
    ) {
        self.counter = counter
        self.int2 = int2
        self.int3 = int3
        self.int4 = int4
        self.int7 = int7
        self.int8 = int8
        self.label = label
        self.appPackage = appPackage
        self.int13 = int13
    }

    func encode(into writer: inout ProtobufWriter) {
        writer.int32(1, counter)
        writer.int32(2, int2)
        writer.int32(3, int3)
        writer.string(4, int4)
        writer.int32(7, int7)
        writer.int32(8, int8)
        writer.string(10, label)
        writer.string(12, appPackage)
        writer.int32(13, int13)
    }

    init(from reader: ProtobufReader) {
        counter = reader.int32(1) ?? 0
        int2 = reader.int32(2) ?? 0
        int3 = reader.int32(3) ?? 0
        int4 = reader.string(4) ?? ""
        int7 = reader.int32(7) ?? 0
        int8 = reader.int32(8) ?? 0
        label = reader.string(10) ?? ""
        appPackage = reader.string(12) ?? ""
        int13 = reader.int32(13) ?? 0
    }
}

/// `RemoteImeKeyInject` — app_info = 1, text_field_status = 2.
/// C'est ce message qui annonce l'application au premier plan.
nonisolated struct RemoteImeKeyInject: Sendable, Equatable {
    var appInfo: RemoteAppInfo
    var textFieldStatus: RemoteTextFieldStatus

    init(appInfo: RemoteAppInfo, textFieldStatus: RemoteTextFieldStatus = RemoteTextFieldStatus()) {
        self.appInfo = appInfo
        self.textFieldStatus = textFieldStatus
    }

    func encode(into writer: inout ProtobufWriter) {
        writer.message(1) { appInfo.encode(into: &$0) }
        writer.message(2) { textFieldStatus.encode(into: &$0) }
    }

    init(from reader: ProtobufReader) throws {
        appInfo = try reader.message(1).map(RemoteAppInfo.init(from:)) ?? RemoteAppInfo()
        textFieldStatus = try reader.message(2).map(RemoteTextFieldStatus.init(from:))
            ?? RemoteTextFieldStatus()
    }
}

/// `RemoteSetVolumeLevel` — unknown1 = 1, unknown2 = 2, player_model = 3,
/// unknown4 = 4, unknown5 = 5, volume_max = 6, volume_level = 7,
/// volume_muted = 8.
///
/// Attention : `volume_max` (6) précède `volume_level` (7). Les intervertir
/// donnerait un VU-mètre plausible mais faux, et un mute jamais détecté.
nonisolated struct RemoteSetVolumeLevel: Sendable, Equatable {
    var unknown1: UInt32
    var unknown2: UInt32
    var playerModel: String
    var unknown4: UInt32
    var unknown5: UInt32
    var volumeMax: UInt32
    var volumeLevel: UInt32
    var volumeMuted: Bool

    init(
        unknown1: UInt32 = 0,
        unknown2: UInt32 = 0,
        playerModel: String = "",
        unknown4: UInt32 = 0,
        unknown5: UInt32 = 0,
        volumeMax: UInt32 = 0,
        volumeLevel: UInt32 = 0,
        volumeMuted: Bool = false
    ) {
        self.unknown1 = unknown1
        self.unknown2 = unknown2
        self.playerModel = playerModel
        self.unknown4 = unknown4
        self.unknown5 = unknown5
        self.volumeMax = volumeMax
        self.volumeLevel = volumeLevel
        self.volumeMuted = volumeMuted
    }

    func encode(into writer: inout ProtobufWriter) {
        writer.uint32(1, unknown1)
        writer.uint32(2, unknown2)
        writer.string(3, playerModel)
        writer.uint32(4, unknown4)
        writer.uint32(5, unknown5)
        writer.uint32(6, volumeMax)
        writer.uint32(7, volumeLevel)
        writer.bool(8, volumeMuted)
    }

    init(from reader: ProtobufReader) {
        unknown1 = reader.uint32(1) ?? 0
        unknown2 = reader.uint32(2) ?? 0
        playerModel = reader.string(3) ?? ""
        unknown4 = reader.uint32(4) ?? 0
        unknown5 = reader.uint32(5) ?? 0
        volumeMax = reader.uint32(6) ?? 0
        volumeLevel = reader.uint32(7) ?? 0
        volumeMuted = reader.bool(8) ?? false
    }

    /// Niveau ramené sur 0-100, comme l'attend `DeviceState.volume`.
    /// `nil` quand la TV n'a pas encore annoncé de maximum : mieux vaut ne rien
    /// afficher qu'un pourcentage inventé.
    var percent: Int? {
        guard volumeMax > 0 else { return nil }
        return Int((volumeLevel * 100 + volumeMax / 2) / volumeMax)
    }
}

/// `RemoteStart` — started = 1. Annonce que la TV est allumée ou éteinte.
nonisolated struct RemoteStart: Sendable, Equatable {
    var started: Bool

    init(started: Bool) { self.started = started }

    func encode(into writer: inout ProtobufWriter) {
        writer.bool(1, started)
    }

    init(from reader: ProtobufReader) {
        started = reader.bool(1) ?? false
    }
}

/// `RemoteError` — value = 1, message = 2 (le message fautif, réémis tel quel).
nonisolated struct RemoteError: Sendable, Equatable {
    var value: Bool
    /// Récursif : `RemoteMessage` contient `RemoteError` qui contient
    /// `RemoteMessage`. La récursion est brisée par l'énumération `indirect`
    /// qui porte les charges utiles de l'enveloppe.
    var message: RemoteMessage?

    init(value: Bool, message: RemoteMessage? = nil) {
        self.value = value
        self.message = message
    }

    func encode(into writer: inout ProtobufWriter) {
        writer.bool(1, value)
        if let message {
            writer.rawMessage(2, message.encoded())
        }
    }

    init(from reader: ProtobufReader) throws {
        value = reader.bool(1) ?? false
        message = try reader.message(2).map { try RemoteMessage(from: $0) }
    }
}

// MARK: - Enveloppe

/// Charge utile de `RemoteMessage`. `indirect` est indispensable :
/// `RemoteError` referme le cycle en contenant un `RemoteMessage`.
///
/// `other` recueille les messages que nous n'exploitons pas (saisie clavier,
/// vocal, lien d'application…). Les garder sous forme brute plutôt que de les
/// rejeter permet de les journaliser sans jamais casser la session : une TV
/// plus récente peut émettre ce que ce fichier ne connaît pas.
nonisolated indirect enum RemotePayload: Sendable, Equatable {
    case none
    case configure(RemoteConfigure)
    case setActive(RemoteSetActive)
    case error(RemoteError)
    case pingRequest(RemotePingRequest)
    case pingResponse(RemotePingResponse)
    case keyInject(RemoteKeyInject)
    case imeKeyInject(RemoteImeKeyInject)
    case start(RemoteStart)
    case setVolumeLevel(RemoteSetVolumeLevel)
    case other(field: Int, payload: [UInt8])

    /// Numéro de champ dans `RemoteMessage`.
    var fieldNumber: Int? {
        switch self {
        case .none: nil
        case .configure: 1
        case .setActive: 2
        case .error: 3
        case .pingRequest: 8
        case .pingResponse: 9
        case .keyInject: 10
        case .imeKeyInject: 20
        case .start: 40
        case .setVolumeLevel: 50
        case .other(let field, _): field
        }
    }
}

/// `RemoteMessage` — remote_configure = 1, remote_set_active = 2,
/// remote_error = 3, remote_ping_request = 8, remote_ping_response = 9,
/// remote_key_inject = 10, remote_ime_key_inject = 20, remote_start = 40,
/// remote_set_volume_level = 50.
nonisolated struct RemoteMessage: Sendable, Equatable {
    var payload: RemotePayload

    init(payload: RemotePayload) { self.payload = payload }

    // MARK: Fabriques (miroir de RemoteMessageManager.js)

    static func configure(model: String, vendor: String) -> RemoteMessage {
        RemoteMessage(payload: .configure(
            RemoteConfigure(deviceInfo: RemoteDeviceInfo(model: model, vendor: vendor))
        ))
    }

    static func setActive(_ active: Int32 = RemoteConfigure.referenceCode) -> RemoteMessage {
        RemoteMessage(payload: .setActive(RemoteSetActive(active: active)))
    }

    /// Réponse au ping : on renvoie la valeur reçue, sinon la TV raccroche.
    static func pingResponse(_ val1: Int32) -> RemoteMessage {
        RemoteMessage(payload: .pingResponse(RemotePingResponse(val1: val1)))
    }

    static func keyInject(_ key: AndroidKeyCode, direction: RemoteDirection = .short) -> RemoteMessage {
        RemoteMessage(payload: .keyInject(RemoteKeyInject(key, direction: direction)))
    }

    // MARK: Encodage

    func encode(into writer: inout ProtobufWriter) {
        switch payload {
        case .none:
            break
        case .configure(let value):
            writer.message(1) { value.encode(into: &$0) }
        case .setActive(let value):
            writer.message(2) { value.encode(into: &$0) }
        case .error(let value):
            writer.message(3) { value.encode(into: &$0) }
        case .pingRequest(let value):
            writer.message(8) { value.encode(into: &$0) }
        case .pingResponse(let value):
            writer.message(9) { value.encode(into: &$0) }
        case .keyInject(let value):
            writer.message(10) { value.encode(into: &$0) }
        case .imeKeyInject(let value):
            writer.message(20) { value.encode(into: &$0) }
        case .start(let value):
            writer.message(40) { value.encode(into: &$0) }
        case .setVolumeLevel(let value):
            writer.message(50) { value.encode(into: &$0) }
        case .other(let field, let payload):
            writer.rawMessage(field, payload)
        }
    }

    func encoded() -> [UInt8] {
        var writer = ProtobufWriter()
        encode(into: &writer)
        return writer.bytes
    }

    /// Prêt à écrire sur la socket : longueur en varint puis message.
    func encodedDelimited() -> [UInt8] {
        ProtobufFrame.delimited(encoded())
    }

    // MARK: Décodage

    init(from reader: ProtobufReader) throws {
        if let inner = try reader.message(1) {
            payload = .configure(try RemoteConfigure(from: inner))
        } else if let inner = try reader.message(2) {
            payload = .setActive(RemoteSetActive(from: inner))
        } else if let inner = try reader.message(3) {
            payload = .error(try RemoteError(from: inner))
        } else if let inner = try reader.message(8) {
            payload = .pingRequest(RemotePingRequest(from: inner))
        } else if let inner = try reader.message(9) {
            payload = .pingResponse(RemotePingResponse(from: inner))
        } else if let inner = try reader.message(10) {
            payload = .keyInject(RemoteKeyInject(from: inner))
        } else if let inner = try reader.message(20) {
            payload = .imeKeyInject(try RemoteImeKeyInject(from: inner))
        } else if let inner = try reader.message(40) {
            payload = .start(RemoteStart(from: inner))
        } else if let inner = try reader.message(50) {
            payload = .setVolumeLevel(RemoteSetVolumeLevel(from: inner))
        } else if let field = reader.fieldNumbers.first, let raw = reader.data(field) {
            payload = .other(field: field, payload: raw)
        } else {
            payload = .none
        }
    }

    static func decode(_ bytes: [UInt8]) throws -> RemoteMessage {
        try RemoteMessage(from: try ProtobufReader(bytes))
    }
}
