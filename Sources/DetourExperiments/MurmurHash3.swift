import Foundation

enum MurmurHash3 {
    // MurmurHash3 x86 32-bit over the low byte of each UTF-16 code unit, as the React Native
    // SDK and the dashboard hash it. For an ASCII key that is the standard MurmurHash3.
    static func hash(_ key: String, seed: UInt32 = 0) -> UInt32 {
        let units = Array(key.utf16)
        let length = units.count
        let remainder = length & 3
        let bytes = length - remainder
        let c1: UInt32 = 0xcc9e_2d51
        let c2: UInt32 = 0x1b87_3593

        func byte(_ index: Int) -> UInt32 {
            UInt32(units[index] & 0xff)
        }

        var h1 = seed
        var i = 0
        while i < bytes {
            var k1 = byte(i) | (byte(i + 1) << 8) | (byte(i + 2) << 16) | (byte(i + 3) << 24)
            i += 4

            k1 = k1 &* c1
            k1 = (k1 << 15) | (k1 >> 17)
            k1 = k1 &* c2

            h1 ^= k1
            h1 = (h1 << 13) | (h1 >> 19)
            h1 = h1 &* 5 &+ 0xe654_6b64
        }

        var k1: UInt32 = 0
        if remainder == 3 {
            k1 ^= byte(i + 2) << 16
        }
        if remainder >= 2 {
            k1 ^= byte(i + 1) << 8
        }
        if remainder >= 1 {
            k1 ^= byte(i)
            k1 = k1 &* c1
            k1 = (k1 << 15) | (k1 >> 17)
            k1 = k1 &* c2
            h1 ^= k1
        }

        h1 ^= UInt32(truncatingIfNeeded: length)
        h1 ^= h1 >> 16
        h1 = h1 &* 0x85eb_ca6b
        h1 ^= h1 >> 13
        h1 = h1 &* 0xc2b2_ae35
        h1 ^= h1 >> 16
        return h1
    }
}

func bucket(deviceID: String, key: String) -> Int {
    Int(MurmurHash3.hash("\(deviceID):\(key)") % 100)
}

func enrollmentBucket(deviceID: String, key: String) -> Int {
    Int(MurmurHash3.hash("\(deviceID):\(key):enroll") % 100)
}

// Keep in sync with the dashboard's `variantsByBucket`. Both test `Fixtures/bucket-vectors.json`.
func bucketToMultiVariant(_ bucket: Int, variants: [String], weights: [String: Double]) -> String {
    guard let last = variants.last else { return "A" }

    func weight(_ variant: String) -> Double {
        max(0, weights[variant] ?? 0)
    }

    let totalWeight = variants.reduce(0) { $0 + weight($1) }
    if totalWeight > 0 {
        let position = Double(bucket) / 100 * totalWeight
        var cumulative: Double = 0
        for variant in variants {
            cumulative += weight(variant)
            if position < cumulative { return variant }
        }
        return last
    }

    let index = (bucket * variants.count) / 100
    return variants[min(index, variants.count - 1)]
}
