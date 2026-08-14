import Foundation

/// Arithmétique minimale sur grands entiers — strictement ce qu'exige le format
/// de clé publique d'ADB, et rien de plus.
///
/// Android ne stocke pas un modulo « brut » : il stocke une clé pré-mâchée pour
/// une exponentiation de Montgomery côté bootloader/adbd, avec deux constantes
/// dérivées (`n0inv` et `rr`) que la bibliothèque standard de Swift ne sait pas
/// produire. D'où ce fichier : deux algorithmes, pas une bibliothèque de grands
/// entiers. Tout est en mots de 32 bits, **poids faible en premier**
/// (`mots[0]` est le mot le moins significatif) — c'est déjà l'ordre attendu
/// par le blob, ce qui évite une conversion de plus au moment sensible.
///
/// Aucun import en dehors de Foundation : ce fichier doit rester compilable
/// seul par `swiftc` pour être vérifiable par le harnais `Tools/`.
nonisolated enum ADBBigInt {

    // MARK: - Conversions d'ordre d'octets

    /// Lit un entier big-endian (l'ordre du DER, donc celui de toutes les
    /// représentations de clés) vers `wordCount` mots de 32 bits de poids faible
    /// en premier.
    ///
    /// Les zéros de tête sont ignorés : le DER ajoute un octet nul devant tout
    /// entier dont le bit de poids fort est à 1, pour le distinguer d'un négatif.
    /// Renvoie `nil` si la valeur ne tient pas dans `wordCount` mots — mieux vaut
    /// un échec net qu'une clé tronquée en silence, qui produirait un refus
    /// d'authentification incompréhensible.
    static func words(fromBigEndian bytes: [UInt8], wordCount: Int) -> [UInt32]? {
        guard wordCount > 0 else { return nil }
        let byteCount = wordCount * 4
        let trimmed = Array(bytes.drop(while: { $0 == 0 }))
        guard trimmed.count <= byteCount else { return nil }

        // Alignement à droite : un modulo plus court que la taille nominale reste
        // valide, il est simplement complété de zéros de poids fort.
        var padded = [UInt8](repeating: 0, count: byteCount - trimmed.count)
        padded.append(contentsOf: trimmed)

        var out = [UInt32](repeating: 0, count: wordCount)
        for i in 0..<wordCount {
            // Le mot d'indice i est le (i+1)-ième groupe de 4 octets en partant
            // de la FIN du tampon big-endian.
            let end = byteCount - i * 4
            out[i] = (UInt32(padded[end - 4]) << 24)
                   | (UInt32(padded[end - 3]) << 16)
                   | (UInt32(padded[end - 2]) << 8)
                   |  UInt32(padded[end - 1])
        }
        return out
    }

    /// Inverse de `words(fromBigEndian:wordCount:)` : rend l'entier en octets
    /// big-endian, longueur fixe `mots.count * 4` (zéros de tête conservés).
    static func bigEndianBytes(from words: [UInt32]) -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(words.count * 4)
        for word in words.reversed() {
            out.append(UInt8(truncatingIfNeeded: word >> 24))
            out.append(UInt8(truncatingIfNeeded: word >> 16))
            out.append(UInt8(truncatingIfNeeded: word >> 8))
            out.append(UInt8(truncatingIfNeeded: word))
        }
        return out
    }

    /// Sérialise les mots dans l'ordre exact du blob Android : mot de poids
    /// faible en premier, chaque mot lui-même en little-endian.
    ///
    /// Conséquence à connaître — et c'est ce que vérifie le harnais : le flux
    /// obtenu est l'**exact renversement** des octets big-endian du modulo.
    /// Une seule inversion oubliée donne une clé que la TV rejette sans rien
    /// dire d'exploitable.
    static func littleEndianBlobBytes(from words: [UInt32]) -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(words.count * 4)
        for word in words {
            out.append(UInt8(truncatingIfNeeded: word))
            out.append(UInt8(truncatingIfNeeded: word >> 8))
            out.append(UInt8(truncatingIfNeeded: word >> 16))
            out.append(UInt8(truncatingIfNeeded: word >> 24))
        }
        return out
    }

    // MARK: - n0inv : inverse modulaire sur un seul mot

    /// Inverse de `x` modulo 2^32, par itération de Newton sur 32 bits.
    ///
    /// Aucune arithmétique multi-mots n'est nécessaire ici : l'inverse ne dépend
    /// que du mot de poids faible du modulo. `nil` si `x` est pair — un entier
    /// pair n'est pas inversible modulo une puissance de deux, et un modulo RSA
    /// est toujours impair.
    static func modularInverse32(_ x: UInt32) -> UInt32? {
        guard x & 1 == 1 else { return nil }

        // Amorce exacte sur 3 bits : pour tout x impair, x * x ≡ 1 (mod 8),
        // donc x est son propre inverse modulo 8.
        var inv = x

        // Newton pour l'inverse : inv ← inv * (2 - x * inv). Chaque passe double
        // le nombre de bits corrects — 3 → 6 → 12 → 24 → 48 — donc quatre passes
        // couvrent largement les 32 bits. Les opérateurs `&*` / `&-` sont
        // volontaires : le débordement EST la réduction modulo 2^32.
        for _ in 0..<4 {
            inv = inv &* (2 &- x &* inv)
        }
        return inv
    }

    /// `n0inv` du blob Android : `-(n[0]^-1) mod 2^32`, soit l'opposé de
    /// l'inverse modulaire du mot de poids faible du modulo.
    ///
    /// Propriété vérifiable d'un coup d'œil (et testée) : `n0inv * n[0]` vaut
    /// `0xFFFFFFFF` sur 32 bits, c'est-à-dire −1.
    static func n0inv(modulusLowWord n0: UInt32) -> UInt32? {
        guard let inv = modularInverse32(n0) else { return nil }
        return 0 &- inv
    }

    // MARK: - rr : (2^32)^(2 * nbMots) mod n

    /// Constante de Montgomery `rr = 2^(2 * 32 * n.count) mod n` — pour un
    /// modulo RSA-2048 (64 mots), c'est `2^4096 mod n`.
    ///
    /// Calculée par doublements successifs modulo `n` en partant de 1 : chaque
    /// étape est un décalage d'un bit suivi d'une soustraction conditionnelle.
    /// C'est volontairement l'algorithme le plus bête possible — pas de
    /// multiplication multi-mots à écrire, donc pas de carry à rater — et 4096
    /// passes sur 64 mots restent instantanées, en regard des centaines de
    /// millisecondes que coûte déjà la génération de la clé RSA.
    ///
    /// `nil` si `n` est vide ou vaut 0 ou 1 : l'invariant « x < n » du
    /// doublement n'aurait plus de sens.
    static func montgomeryRR(modulus n: [UInt32]) -> [UInt32]? {
        let count = n.count
        guard count > 0 else { return nil }
        guard !isLessThanTwo(n) else { return nil }

        var x = [UInt32](repeating: 0, count: count)
        x[0] = 1

        // 2 * 32 * count doublements : on part de 2^0 et on veut 2^(2*32*count).
        let doublings = count * 64
        for _ in 0..<doublings {
            let carry = shiftLeftOne(&x)
            // Invariant d'entrée : x < n, donc 2x < 2n et le bit sorti vaut au
            // plus 1. S'il vaut 1, alors 2x ≥ 2^(32*count) > n : la soustraction
            // est obligatoire, et inutile de comparer. Sinon on compare.
            if carry != 0 || !isLess(x, n) {
                subtractInPlace(&x, n)
            }
        }
        return x
    }

    // MARK: - Primitives sur tableaux de mots (poids faible en premier)

    /// Décale `a` d'un bit vers la gauche ; renvoie le bit sorti du mot de poids
    /// fort (0 ou 1).
    static func shiftLeftOne(_ a: inout [UInt32]) -> UInt32 {
        var carry: UInt32 = 0
        for i in 0..<a.count {
            // Le bit de poids fort du mot courant devient la retenue du suivant :
            // il faut le lire AVANT d'écraser a[i].
            let next = a[i] >> 31
            a[i] = (a[i] << 1) | carry
            carry = next
        }
        return carry
    }

    /// Vrai si `a < b`. Les deux tableaux doivent avoir la même longueur ;
    /// la comparaison part du mot de poids fort, donc de la fin du tableau.
    static func isLess(_ a: [UInt32], _ b: [UInt32]) -> Bool {
        guard a.count == b.count else { return a.count < b.count }
        var i = a.count - 1
        while i >= 0 {
            if a[i] != b[i] { return a[i] < b[i] }
            i -= 1
        }
        return false
    }

    /// `a -= b`, propagation d'emprunt de bas en haut. Suppose `a >= b` ; sinon
    /// le résultat est le complément modulo 2^(32 * a.count), ce qui n'arrive
    /// jamais dans les appels de ce fichier (la soustraction est conditionnée).
    static func subtractInPlace(_ a: inout [UInt32], _ b: [UInt32]) {
        guard a.count == b.count else { return }
        var borrow: UInt32 = 0
        for i in 0..<a.count {
            let (partial, under1) = a[i].subtractingReportingOverflow(b[i])
            let (result, under2) = partial.subtractingReportingOverflow(borrow)
            a[i] = result
            borrow = (under1 || under2) ? 1 : 0
        }
    }

    /// Vrai si la valeur représentée vaut 0 ou 1.
    static func isLessThanTwo(_ a: [UInt32]) -> Bool {
        guard let low = a.first else { return true }
        for i in 1..<a.count where a[i] != 0 { return false }
        return low < 2
    }

    /// Longueur en bits de la valeur (0 pour zéro). Sert à vérifier qu'un modulo
    /// annoncé « 2048 bits » en fait bien 2048 : adbd refuse tout le reste.
    static func bitLength(_ a: [UInt32]) -> Int {
        var i = a.count - 1
        while i >= 0 {
            if a[i] != 0 {
                return i * 32 + (32 - Int(a[i].leadingZeroBitCount))
            }
            i -= 1
        }
        return 0
    }
}
