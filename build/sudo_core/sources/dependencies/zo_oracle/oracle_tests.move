#[test_only]
module zo_oracle::oracle_tests {
    use zo_oracle::oracle;
    use zo_oracle::core;
    use zo_oracle::zo_i64;

    /// Must match oracle::MAX_SAFE_DIFF (u128::MAX / 1e12). Used for overflow boundary tests.
    const MAX_SAFE_DIFF: u128 = 340282366920938463463374607u128;

    #[test]
    fun test_validate_slippage_same_price_same_expo() {
        let expo = zo_i64::new(18, true); // -18
        let a = core::make_stork_price(50000000000000000000, expo, 0, 0);
        let b = core::make_stork_price(50000000000000000000, expo, 0, 0);
        oracle::validate_slippage_for_test(&a, &b, 1000000000000000000); // 1% max
    }

    #[test]
    fun test_validate_slippage_same_real_price_different_expo() {
        // Pyth-style: 50e6 @ -6 => real 50. Stork-style: 50e18 @ -18 => real 50.
        let expo_pyth = zo_i64::new(6, true);
        let expo_stork = zo_i64::new(18, true);
        let pyth = core::make_pyth_price(50000000, expo_pyth, 0, 0);
        let stork = core::make_stork_price(50000000000000000000, expo_stork, 0, 0);
        oracle::validate_slippage_for_test(&pyth, &stork, 1000000000000000000); // 1%
    }

    #[test]
    fun test_validate_slippage_within_slippage_1pct() {
        let expo = zo_i64::new(18, true);
        // Slippage away from a: a = 100e18 (ref), b = 101e18 => diff 1e18, deviation 1e18*1e12/100e18 <= 1e12, 1% max
        let a = core::make_stork_price(100000000000000000000, expo, 0, 0);
        let b = core::make_stork_price(101000000000000000000, expo, 0, 0);
        oracle::validate_slippage_for_test(&a, &b, 1000000000000000000); // 1%
    }

    #[test]
    #[expected_failure(abort_code = oracle::E_SLIPPAGE_EXCEEDED)]
    fun test_validate_slippage_exceeds_slippage() {
        let expo = zo_i64::new(18, true);
        // With symmetric calculation using average: a = 100e18, b = 400e18
        // avg = (100e18 + 400e18) / 2 = 250e18
        // diff = 300e18, deviation_scaled = 300e18 * 1e12 / 250e18 = 1.2e12
        // threshold for 100% (max_slippage = 1e18) = 1e18 / (1e18 / 1e12) = 1e12
        // 1.2e12 > 1e12, so this exceeds the threshold
        let a = core::make_stork_price(100000000000000000000, expo, 0, 0);  // 100e18
        let b = core::make_stork_price(400000000000000000000, expo, 0, 0);  // 400e18
        oracle::validate_slippage_for_test(&a, &b, 1000000000000000000); // 100% max = 1e18
    }

    #[test]
    fun test_validate_slippage_max_safe_diff_boundary_pass() {
        let expo = zo_i64::new(18, true);
        // Slippage away from a: a = 1e27 + MAX_SAFE_DIFF (ref), b = 1e27. diff = MAX_SAFE_DIFF, deviation = diff*1e12/norm_a < 1e12
        let norm_a: u128 = 1000000000000000000000000000 + MAX_SAFE_DIFF; // 1e27 + MAX_SAFE_DIFF
        let norm_b: u128 = 1000000000000000000000000000; // 1e27
        let a = core::make_stork_price(norm_a, expo, 0, 0);
        let b = core::make_stork_price(norm_b, expo, 0, 0);
        oracle::validate_slippage_for_test(&a, &b, 1000000000000000000); // 1%
    }

    #[test]
    #[expected_failure(abort_code = oracle::E_SLIPPAGE_OVERFLOW)]
    fun test_validate_slippage_diff_over_max_safe() {
        let expo = zo_i64::new(18, true);
        // diff = MAX_SAFE_DIFF + 1 > MAX_SAFE_DIFF (overflow check before deviation)
        let norm_a: u128 = 1000000000000000000 + MAX_SAFE_DIFF + 1; // 1e18 + MAX_SAFE_DIFF + 1
        let norm_b: u128 = 1000000000000000000; // 1e18
        let a = core::make_stork_price(norm_a, expo, 0, 0);
        let b = core::make_stork_price(norm_b, expo, 0, 0);
        oracle::validate_slippage_for_test(&a, &b, 1000000000000000000);
    }

    #[test]
    fun test_validate_slippage_zero_diff() {
        let expo = zo_i64::new(8, true);
        let a = core::make_pyth_price(12345678, expo, 100, 0);
        let b = core::make_pyth_price(12345678, expo, 200, 0);
        oracle::validate_slippage_for_test(&a, &b, 0); // 0% max, diff 0 => ok
    }

    // ============ Zero Price Tests ============

    #[test]
    #[expected_failure(abort_code = oracle::E_ZERO_PRICE)]
    fun test_validate_slippage_zero_price_a() {
        let expo = zo_i64::new(18, true);
        let a = core::make_stork_price(0, expo, 0, 0);
        let b = core::make_stork_price(100000000000000000000, expo, 0, 0);
        oracle::validate_slippage_for_test(&a, &b, 1000000000000000000);
    }

    #[test]
    #[expected_failure(abort_code = oracle::E_ZERO_PRICE)]
    fun test_validate_slippage_zero_price_b() {
        let expo = zo_i64::new(18, true);
        let a = core::make_stork_price(100000000000000000000, expo, 0, 0);
        let b = core::make_stork_price(0, expo, 0, 0);
        oracle::validate_slippage_for_test(&a, &b, 1000000000000000000);
    }

    #[test]
    #[expected_failure(abort_code = oracle::E_ZERO_PRICE)]
    fun test_validate_slippage_both_zero_prices() {
        let expo = zo_i64::new(18, true);
        let a = core::make_stork_price(0, expo, 0, 0);
        let b = core::make_stork_price(0, expo, 0, 0);
        oracle::validate_slippage_for_test(&a, &b, 1000000000000000000);
    }

    // ============ Symmetric Slippage Tests ============

    #[test]
    fun test_validate_slippage_symmetric() {
        // Test that slippage is the same regardless of which price is larger
        // With symmetric calculation: deviation = diff * scale / avg
        let expo = zo_i64::new(18, true);
        let price_100 = core::make_stork_price(100000000000000000000, expo, 0, 0); // 100e18
        let price_101 = core::make_stork_price(101000000000000000000, expo, 0, 0); // 101e18

        // Both orderings should pass with 2% max slippage
        oracle::validate_slippage_for_test(&price_100, &price_101, 20000000000000000); // 2%
        oracle::validate_slippage_for_test(&price_101, &price_100, 20000000000000000); // 2%
    }

    // ============ Exponent Bounds Tests ============

    #[test]
    fun test_normalize_positive_exponent_boundary() {
        // Positive exponent up to 20 should work (18 + 20 = 38, max for pow10)
        let expo_pos = zo_i64::new(20, false); // +20
        let a = core::make_pyth_price(1, expo_pos, 0, 0);
        let b = core::make_pyth_price(1, expo_pos, 0, 0);
        // This should not abort due to exponent bounds
        oracle::validate_slippage_for_test(&a, &b, 1000000000000000000);
    }

    #[test]
    #[expected_failure(abort_code = oracle::E_EXPONENT_OOB)]
    fun test_normalize_positive_exponent_overflow() {
        // Positive exponent > 20 should fail (18 + 21 = 39, exceeds max for pow10)
        let expo_pos = zo_i64::new(21, false); // +21
        let a = core::make_pyth_price(1, expo_pos, 0, 0);
        let b = core::make_pyth_price(1, expo_pos, 0, 0);
        oracle::validate_slippage_for_test(&a, &b, 1000000000000000000);
    }

    #[test]
    fun test_normalize_negative_exponent_boundary() {
        // Negative exponent up to -18 should work (18 - 18 = 0)
        let expo_neg = zo_i64::new(18, true); // -18
        let a = core::make_pyth_price(1000000000000000000, expo_neg, 0, 0);
        let b = core::make_pyth_price(1000000000000000000, expo_neg, 0, 0);
        // This should not abort due to exponent bounds
        oracle::validate_slippage_for_test(&a, &b, 1000000000000000000);
    }

    #[test]
    #[expected_failure(abort_code = oracle::E_EXPONENT_OOB)]
    fun test_normalize_negative_exponent_overflow() {
        // Negative exponent > 18 should fail (would result in negative pow10 argument)
        let expo_neg = zo_i64::new(19, true); // -19
        let a = core::make_pyth_price(1, expo_neg, 0, 0);
        let b = core::make_pyth_price(1, expo_neg, 0, 0);
        oracle::validate_slippage_for_test(&a, &b, 1000000000000000000);
    }
}
