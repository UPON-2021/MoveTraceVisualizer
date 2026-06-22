module zo_oracle::zo_i128 {

    // === Errors ===

    const EMagnitudeTooLarge: u64 = 0;
    const EInvalidSign: u64 = 1;

    // === Constants ===
    
    const MAX_POSITIVE_MAGNITUDE: u128 = (1 << 127) - 1;
    const MAX_NEGATIVE_MAGNITUDE: u128 = (1 << 127);

    // === Structs ===

    // the magnitude is the absolute value of the number
    // positive 1 is represented as (1, false)
    // negative 1 is represented as (1, true)
    public struct I128 has copy, drop, store {
        // sign of the i128, True if positive, false if negative
        negative: bool,
        // magnitude of the i128
        magnitude: u128,
    }

    // === Public Functions ===

    public fun new(magnitude: u128, negative: bool): I128 {
        let mut negative = negative;
        if (!negative) {
            assert!(magnitude <= MAX_POSITIVE_MAGNITUDE, EMagnitudeTooLarge);
        } else {
            assert!(magnitude <= MAX_NEGATIVE_MAGNITUDE, EMagnitudeTooLarge);
        };

        // Ensure consistent 0 representation corresponding to twos complements(positive sign)
        if (magnitude == 0) {
            negative = false;
        };
        I128 { 
            negative, 
            magnitude 
        }
    }

    public fun is_negative(i128: &I128): bool {
        i128.negative
    }

    public fun get_magnitude_if_negative(i128: &I128): u128 {
        assert!(is_negative(i128), EInvalidSign);
        i128.magnitude
    }

    public fun get_magnitude_if_positive(i128: &I128): u128 {
        assert!(!is_negative(i128), EInvalidSign);
        i128.magnitude
    }

    public fun get_magnitude(i128: &I128): u128 {
        i128.magnitude
    }

    // from u128 to i128, assumes value is in twos complement representation
    public fun from_u128(value: u128): I128 {
        // Check the MSB for sign
        let negative = (value >> 127) == 1;
        if (!negative) {
            // if positive, keep the value as is
            new(value, false)
        } else {
            // if negative, convert from twos complement
            let neg_value = (value ^ 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF) + 1;
            new(neg_value, true)
        }
    }
    
    /// Converts the I128 to a 32-byte big-endian two's-complement representation
    /// (int256-compatible: sign-extended to 256 bits)
    public fun to_bytes(value: I128): vector<u8> {
        let mut bytes = vector::empty<u8>();
        let mut_value = if (value.negative) {
            // convert to twos complement
            (value.magnitude - 1) ^ 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF
        } else {
            value.magnitude
        };
        let pad_byte: u8 = if (value.negative) { 0xFF } else { 0x00 };
        
        // Convert to 32-byte big-endian: high 16 bytes are sign extension, low 16 are value
        let mut i = 32;
        while (i > 0) {
            i = i - 1;
            let idx = i;
            let byte = if (idx >= 16) {
                pad_byte
            } else {
                ((mut_value >> (idx * 8)) & 0xFFu128) as u8
            };
            vector::push_back(&mut bytes, byte);
        };

        bytes
    }

    #[test]
    fun test_to_bytes() {
        let val: u128 = 0x0102030405060708090A0B0C0D0E0F10u128;
        let bytes = to_bytes(new(val, false));
        assert!(vector::length(&bytes) == 32, 0);
        let mut i: u64 = 0;
        while (i < 16) {
            assert!(*vector::borrow(&bytes, i) == 0u8, 1);
            i = i + 1;
        };
        let mut j: u64 = 0;
        while (j < 16) {
            let shift: u8 = ((15 - j) * 8) as u8;
            let byte = ((val >> shift) & 0xFFu128) as u8;
            assert!(*vector::borrow(&bytes, 16 + j) == byte, 2);
            j = j + 1;
        };

        // Negative value (-1): expect 32 bytes of 0xFF after sign extension
        let neg_bytes = to_bytes(new(1, true));
        let mut k: u64 = 0;
        while (k < 32) {
            assert!(*vector::borrow(&neg_bytes, k) == 0xFFu8, 3);
            k = k + 1;
        };
    }

    // ============ new() Tests ============

    #[test]
    fun test_new_positive_zero() {
        let zero = new(0, false);
        assert!(!is_negative(&zero), 0);
        assert!(get_magnitude(&zero) == 0, 1);
    }

    #[test]
    fun test_new_negative_zero_normalizes_to_positive() {
        // Negative zero should be normalized to positive zero
        let zero = new(0, true);
        assert!(!is_negative(&zero), 0);
        assert!(get_magnitude(&zero) == 0, 1);
    }

    #[test]
    fun test_new_positive_values() {
        let one = new(1, false);
        assert!(!is_negative(&one), 0);
        assert!(get_magnitude(&one) == 1, 1);

        let large = new(1000000, false);
        assert!(!is_negative(&large), 2);
        assert!(get_magnitude(&large) == 1000000, 3);
    }

    #[test]
    fun test_new_negative_values() {
        let neg_one = new(1, true);
        assert!(is_negative(&neg_one), 0);
        assert!(get_magnitude(&neg_one) == 1, 1);

        let neg_large = new(1000000, true);
        assert!(is_negative(&neg_large), 2);
        assert!(get_magnitude(&neg_large) == 1000000, 3);
    }

    #[test]
    fun test_new_max_positive() {
        // Max positive: 2^127 - 1
        let max_pos = new(MAX_POSITIVE_MAGNITUDE, false);
        assert!(!is_negative(&max_pos), 0);
        assert!(get_magnitude(&max_pos) == MAX_POSITIVE_MAGNITUDE, 1);
    }

    #[test]
    fun test_new_max_negative() {
        // Max negative: -2^127 (magnitude = 2^127)
        let max_neg = new(MAX_NEGATIVE_MAGNITUDE, true);
        assert!(is_negative(&max_neg), 0);
        assert!(get_magnitude(&max_neg) == MAX_NEGATIVE_MAGNITUDE, 1);
    }

    #[test]
    #[expected_failure(abort_code = EMagnitudeTooLarge)]
    fun test_new_positive_overflow() {
        // 2^127 is too large for positive (max is 2^127 - 1)
        new(MAX_NEGATIVE_MAGNITUDE, false);
    }

    #[test]
    #[expected_failure(abort_code = EMagnitudeTooLarge)]
    fun test_new_negative_overflow() {
        // 2^127 + 1 is too large for negative
        new(MAX_NEGATIVE_MAGNITUDE + 1, true);
    }

    // ============ is_negative() Tests ============

    #[test]
    fun test_is_negative_positive_value() {
        let pos = new(42, false);
        assert!(!is_negative(&pos), 0);
    }

    #[test]
    fun test_is_negative_negative_value() {
        let neg = new(42, true);
        assert!(is_negative(&neg), 0);
    }

    #[test]
    fun test_is_negative_zero() {
        let zero = new(0, false);
        assert!(!is_negative(&zero), 0);
    }

    // ============ get_magnitude_if_negative/positive() Tests ============

    #[test]
    fun test_get_magnitude_if_negative_success() {
        let neg = new(42, true);
        assert!(get_magnitude_if_negative(&neg) == 42, 0);
    }

    #[test]
    #[expected_failure(abort_code = EInvalidSign)]
    fun test_get_magnitude_if_negative_failure_on_positive() {
        let pos = new(42, false);
        get_magnitude_if_negative(&pos);
    }

    #[test]
    fun test_get_magnitude_if_positive_success() {
        let pos = new(42, false);
        assert!(get_magnitude_if_positive(&pos) == 42, 0);
    }

    #[test]
    #[expected_failure(abort_code = EInvalidSign)]
    fun test_get_magnitude_if_positive_failure_on_negative() {
        let neg = new(42, true);
        get_magnitude_if_positive(&neg);
    }

    #[test]
    fun test_get_magnitude_if_positive_zero() {
        // Zero is positive, so this should succeed
        let zero = new(0, false);
        assert!(get_magnitude_if_positive(&zero) == 0, 0);
    }

    // ============ get_magnitude() Tests ============

    #[test]
    fun test_get_magnitude_positive() {
        let pos = new(12345, false);
        assert!(get_magnitude(&pos) == 12345, 0);
    }

    #[test]
    fun test_get_magnitude_negative() {
        let neg = new(12345, true);
        assert!(get_magnitude(&neg) == 12345, 0);
    }

    #[test]
    fun test_get_magnitude_zero() {
        let zero = new(0, false);
        assert!(get_magnitude(&zero) == 0, 0);
    }

    // ============ from_u128() Tests ============

    #[test]
    fun test_from_u128_zero() {
        let zero = from_u128(0);
        assert!(!is_negative(&zero), 0);
        assert!(get_magnitude(&zero) == 0, 1);
    }

    #[test]
    fun test_from_u128_positive_one() {
        let one = from_u128(1);
        assert!(!is_negative(&one), 0);
        assert!(get_magnitude(&one) == 1, 1);
    }

    #[test]
    fun test_from_u128_positive_value() {
        let val = from_u128(1000000);
        assert!(!is_negative(&val), 0);
        assert!(get_magnitude(&val) == 1000000, 1);
    }

    #[test]
    fun test_from_u128_max_positive() {
        // Max positive in two's complement: 0x7FFF...FFFF = 2^127 - 1
        let max_pos = from_u128(0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF);
        assert!(!is_negative(&max_pos), 0);
        assert!(get_magnitude(&max_pos) == MAX_POSITIVE_MAGNITUDE, 1);
    }

    #[test]
    fun test_from_u128_minus_one() {
        // -1 in two's complement: 0xFFFF...FFFF
        let minus_one = from_u128(0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF);
        assert!(is_negative(&minus_one), 0);
        assert!(get_magnitude(&minus_one) == 1, 1);
    }

    #[test]
    fun test_from_u128_min_negative() {
        // Min negative in two's complement: 0x8000...0000 = -2^127
        let min_neg = from_u128(0x80000000000000000000000000000000);
        assert!(is_negative(&min_neg), 0);
        assert!(get_magnitude(&min_neg) == MAX_NEGATIVE_MAGNITUDE, 1);
    }

    #[test]
    fun test_from_u128_negative_two() {
        // -2 in two's complement: 0xFFFF...FFFE
        let minus_two = from_u128(0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFE);
        assert!(is_negative(&minus_two), 0);
        assert!(get_magnitude(&minus_two) == 2, 1);
    }

    #[test]
    fun test_from_u128_negative_large() {
        // -1000000 in two's complement
        // To get -N: (~N) + 1, so representation = 0xFFFF...FFFF - N + 1 = 0x10000...0000 - N
        // For -1000000: 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF - 1000000 + 1
        let twos_comp = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFF0BDC0u128; // -1000000 in 128-bit two's complement
        let neg_large = from_u128(twos_comp);
        assert!(is_negative(&neg_large), 0);
        assert!(get_magnitude(&neg_large) == 1000000, 1);
    }

    // ============ to_bytes() Additional Tests ============

    #[test]
    fun test_to_bytes_zero() {
        let zero = new(0, false);
        let bytes = to_bytes(zero);
        assert!(vector::length(&bytes) == 32, 0);

        // All 32 bytes should be 0x00
        let mut i: u64 = 0;
        while (i < 32) {
            assert!(*vector::borrow(&bytes, i) == 0x00u8, 1);
            i = i + 1;
        };
    }

    #[test]
    fun test_to_bytes_one() {
        let one = new(1, false);
        let bytes = to_bytes(one);
        assert!(vector::length(&bytes) == 32, 0);

        // First 31 bytes should be 0x00, last byte should be 0x01
        let mut i: u64 = 0;
        while (i < 31) {
            assert!(*vector::borrow(&bytes, i) == 0x00u8, 1);
            i = i + 1;
        };
        assert!(*vector::borrow(&bytes, 31) == 0x01u8, 2);
    }

    #[test]
    fun test_to_bytes_negative_two() {
        // -2 in two's complement (256-bit): 0xFFFF...FFFE
        let neg_two = new(2, true);
        let bytes = to_bytes(neg_two);
        assert!(vector::length(&bytes) == 32, 0);

        // First 31 bytes should be 0xFF, last byte should be 0xFE
        let mut i: u64 = 0;
        while (i < 31) {
            assert!(*vector::borrow(&bytes, i) == 0xFFu8, 1);
            i = i + 1;
        };
        assert!(*vector::borrow(&bytes, 31) == 0xFEu8, 2);
    }

    #[test]
    fun test_to_bytes_min_negative() {
        // -2^127 in two's complement
        let min_neg = new(MAX_NEGATIVE_MAGNITUDE, true);
        let bytes = to_bytes(min_neg);
        assert!(vector::length(&bytes) == 32, 0);

        // First 16 bytes should be 0xFF (sign extension)
        let mut i: u64 = 0;
        while (i < 16) {
            assert!(*vector::borrow(&bytes, i) == 0xFFu8, 1);
            i = i + 1;
        };
        // Byte 16 should be 0x80 (MSB of the value)
        assert!(*vector::borrow(&bytes, 16) == 0x80u8, 2);
        // Remaining 15 bytes should be 0x00
        let mut j: u64 = 17;
        while (j < 32) {
            assert!(*vector::borrow(&bytes, j) == 0x00u8, 3);
            j = j + 1;
        };
    }

    #[test]
    fun test_to_bytes_max_positive() {
        // Max positive: 2^127 - 1 = 0x7FFF...FFFF
        let max_pos = new(MAX_POSITIVE_MAGNITUDE, false);
        let bytes = to_bytes(max_pos);
        assert!(vector::length(&bytes) == 32, 0);

        // First 16 bytes should be 0x00 (sign extension)
        let mut i: u64 = 0;
        while (i < 16) {
            assert!(*vector::borrow(&bytes, i) == 0x00u8, 1);
            i = i + 1;
        };
        // Byte 16 should be 0x7F (MSB of the value)
        assert!(*vector::borrow(&bytes, 16) == 0x7Fu8, 2);
        // Remaining 15 bytes should be 0xFF
        let mut j: u64 = 17;
        while (j < 32) {
            assert!(*vector::borrow(&bytes, j) == 0xFFu8, 3);
            j = j + 1;
        };
    }

    // ============ Roundtrip Tests ============

    #[test]
    fun test_roundtrip_from_u128_positive() {
        // Test that from_u128 correctly interprets positive two's complement values
        let original: u128 = 12345678;
        let i128_val = from_u128(original);
        assert!(!is_negative(&i128_val), 0);
        assert!(get_magnitude(&i128_val) == original, 1);
    }

    #[test]
    fun test_roundtrip_from_u128_negative() {
        // -12345678 in two's complement
        let twos_comp = 0xFFFFFFFFFFFFFFFFFFFFFFFFFF439EB2u128;
        let i128_val = from_u128(twos_comp);
        assert!(is_negative(&i128_val), 0);
        assert!(get_magnitude(&i128_val) == 12345678, 1);
    }

    // ============ Edge Case Tests ============

    #[test]
    fun test_boundary_positive_negative() {
        // Test values right at the boundary
        // 2^127 - 1 is max positive
        let just_under_boundary = new(MAX_POSITIVE_MAGNITUDE, false);
        assert!(!is_negative(&just_under_boundary), 0);

        // 2^127 can only be negative
        let at_boundary = new(MAX_NEGATIVE_MAGNITUDE, true);
        assert!(is_negative(&at_boundary), 1);
    }
}

