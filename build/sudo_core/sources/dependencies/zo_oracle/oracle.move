module zo_oracle::oracle {
    use sui::clock::Clock;

    use pyth_v1::price_info::PriceInfoObject as PythFeeder;
    use pyth_lazer::update::Update;
    use pyth_lazer::update_v2::Update as UpdateV2;
    use stork::state::StorkState;

    use zo_oracle::zo_i64::{Self as i64};
    use zo_oracle::core::{Self, OracleRegistry, NormalizedPrice};
    use zo_oracle::pyth_adapter;
    use zo_oracle::pyth_pro_adapter;
    use zo_oracle::stork_adapter;

    const E_SLIPPAGE_EXCEEDED: u64 = 13;
    const E_NO_SOURCE_ENABLED: u64 = 14;
    const E_NORMALIZE_OVERFLOW: u64 = 15;
    const E_EXPONENT_OOB: u64 = 16;
    const E_SLIPPAGE_OVERFLOW: u64 = 17;
    const E_ZERO_PRICE: u64 = 18;
    /// Symbol config does not have `SOURCE_PYTH_PRO` in `enabled_sources`.
    const E_PYTH_PRO_NOT_ENABLED: u64 = 27;
    /// Scale for deviation computation. diff * DEVIATION_COMPUTE_SCALE must fit in u128.
    /// max_slippage is in 1e18 units; we check deviation_scale <= max_slippage / (1e18 / DEVIATION_COMPUTE_SCALE).
    const DEVIATION_COMPUTE_SCALE: u128 = 1000000000000; // 1e12
    /// u128::MAX / 1e12, so diff * 1e12 does not overflow when diff <= this.
    const MAX_SAFE_DIFF: u128 = 340282366920938463463374607u128;

    // ============ Events ============

    /// Emitted when slippage validation is performed between two price sources
    public struct SlippageValidated has copy, drop {
        price_a: u128,
        price_b: u128,
        deviation_scaled: u128,
        threshold: u128,
    }

    /// Get validated price for type I with slippage check
    /// For Pyth Core + Stork Price
    public fun get_validated_price<I>(
        registry: &OracleRegistry,
        pyth_feeder: &PythFeeder,
        stork_state: &StorkState,
        clock: &Clock,
        max_staleness_seconds: u64,
    ): NormalizedPrice {
        core::check_version(registry);
        let config = core::get_config<I>(registry);
        let pyth_enabled = core::is_pyth_enabled(config);
        let stork_enabled = core::is_stork_enabled(config);

        if (pyth_enabled && stork_enabled) {
            let pyth_price = pyth_adapter::get_pyth_price<I>(registry, pyth_feeder, clock, max_staleness_seconds);
            let stork_price = stork_adapter::get_stork_price<I>(registry, stork_state, clock, max_staleness_seconds);

            let max_slippage = core::config_max_slippage(config);
            validate_slippage(&pyth_price, &stork_price, max_slippage);

            pyth_price
        } else if (pyth_enabled) {
            pyth_adapter::get_pyth_price<I>(registry, pyth_feeder, clock, max_staleness_seconds)
        } else if (stork_enabled) {
            stork_adapter::get_stork_price<I>(registry, stork_state, clock, max_staleness_seconds)
        } else {
            abort E_NO_SOURCE_ENABLED
        }
    }

    /// Validated Pyth Pro (Lazer) price for symbols that enable `SOURCE_PYTH_PRO` in `enabled_sources`.
    ///
    /// Call this when the PTB has already verified a `Update` (e.g. via
    /// `pyth_lazer::pyth_lazer::parse_and_verify_le_ecdsa_update`). If Stork is also enabled,
    /// the Pyth Pro price is cross-checked against Stork under `max_slippage`; the returned
    /// price is always the Pyth Pro normalization (same convention as `get_validated_price` when
    /// both Pyth and Stork are on, which returns the Pyth-side price after validation).
    ///
    /// - `max_staleness_ms`: staleness bound for the Lazer `Update` (caller supplies ms; Lazer
    ///   `Update::timestamp` is Unix microseconds). When Stork is
    ///   enabled, Stork staleness uses `max(1, max_staleness_ms / 1000)` seconds (minimum 1 second).
    public fun get_validated_pyth_pro_price<I>(
        registry: &OracleRegistry,
        update: &Update,
        stork_state: &StorkState,
        clock: &Clock,
        max_staleness_ms: u64,
    ): NormalizedPrice {
        core::check_version(registry);
        let config = core::get_config<I>(registry);
        assert!(core::is_pyth_pro_enabled(config), E_PYTH_PRO_NOT_ENABLED);

        let pyth_pro_price =
            pyth_pro_adapter::get_pyth_pro_price<I>(registry, update, clock, max_staleness_ms);

        if (core::is_stork_enabled(config)) {
            let max_staleness_seconds = if (max_staleness_ms >= 1000) { max_staleness_ms / 1000 } else { 1 };
            let stork_price =
                stork_adapter::get_stork_price<I>(registry, stork_state, clock, max_staleness_seconds);
            let max_slippage = core::config_max_slippage(config);
            validate_slippage(&pyth_pro_price, &stork_price, max_slippage);
            pyth_pro_price
        } else {
            pyth_pro_price
        }
    }

    /// Compatibility wrapper for callers that already use `pyth_lazer::update_v2::Update`.
    /// The current `pyth_lazer` package exposes the same accessors on both `update` and `update_v2`.
    public fun get_validated_pyth_pro_price_v2<I>(
        registry: &OracleRegistry,
        update: &UpdateV2,
        stork_state: &StorkState,
        clock: &Clock,
        max_staleness_ms: u64,
    ): NormalizedPrice {
        core::check_version(registry);
        let config = core::get_config<I>(registry);
        assert!(core::is_pyth_pro_enabled(config), E_PYTH_PRO_NOT_ENABLED);

        let pyth_pro_price =
            get_pyth_pro_price_v2<I>(registry, update, clock, max_staleness_ms);

        if (core::is_stork_enabled(config)) {
            let max_staleness_seconds = if (max_staleness_ms >= 1000) { max_staleness_ms / 1000 } else { 1 };
            let stork_price =
                stork_adapter::get_stork_price<I>(registry, stork_state, clock, max_staleness_seconds);
            let max_slippage = core::config_max_slippage(config);
            validate_slippage(&pyth_pro_price, &stork_price, max_slippage);
            pyth_pro_price
        } else {
            pyth_pro_price
        }
    }

    /// Compatibility wrapper for callers that already use `pyth_lazer::update_v2::Update`.
    public fun get_pyth_pro_price_v2<I>(
        registry: &OracleRegistry,
        update: &UpdateV2,
        clock: &Clock,
        max_staleness_ms: u64,
    ): NormalizedPrice {
        pyth_pro_adapter::get_pyth_pro_price_v2<I>(registry, update, clock, max_staleness_ms)
    }

    /// Check if a price is stale
    public fun is_price_stale(
        p: &NormalizedPrice,
        current_time: u64,
        max_age_seconds: u64,
    ): bool {
        let publish_time = core::publish_time(p);
        let age = if (current_time > publish_time) {
            current_time - publish_time
        } else {
            0
        };
        age > max_age_seconds
    }

    /// Validate that the slippage between two prices is within the allowed threshold.
    /// Uses price_a as denominator since we use price_a as reference price.
    fun validate_slippage(
        price_a: &NormalizedPrice,
        price_b: &NormalizedPrice,
        max_slippage: u64,
    ) {
        let norm_a = normalize_to_e18(core::price(price_a), &core::expo(price_a));
        let norm_b = normalize_to_e18(core::price(price_b), &core::expo(price_b));

        // Check individual prices are non-zero before calculating average
        assert!(norm_a > 0 && norm_b > 0, E_ZERO_PRICE);

        let diff = if (norm_a > norm_b) { norm_a - norm_b } else { norm_b - norm_a };
        assert!(diff <= MAX_SAFE_DIFF, E_SLIPPAGE_OVERFLOW);
        let deviation_scaled = diff * DEVIATION_COMPUTE_SCALE / norm_a;
        let threshold = (max_slippage as u128) / (core::price_deviation_scale() / DEVIATION_COMPUTE_SCALE);
        assert!(deviation_scaled <= threshold, E_SLIPPAGE_EXCEEDED);

        sui::event::emit(SlippageValidated {
            price_a: norm_a,
            price_b: norm_b,
            deviation_scaled,
            threshold,
        });
    }

    /// 10^n as u128. n must be <= 38 (10^38 fits in u128).
    fun pow10(n: u64): u128 {
        assert!(n <= 38, E_EXPONENT_OOB);
        let mut r: u128 = 1;
        let mut i = 0u64;
        while (i < n) {
            r = r * 10;
            i = i + 1;
        };
        r
    }

    #[test_only]
    /// Exposes validate_slippage for unit tests.
    public fun validate_slippage_for_test(
        price_a: &NormalizedPrice,
        price_b: &NormalizedPrice,
        max_slippage: u64,
    ) {
        validate_slippage(price_a, price_b, max_slippage);
    }

    /// Normalize (price, expo) to 1e18 units: real = price * 10^expo, result = real * 10^18.
    /// Negative expo -k: result = price * 10^(18-k); requires k <= 18 (so 18-k >= 0).
    /// Positive expo +k: result = price * 10^(18+k); requires k <= 20 (so 18+k <= 38, max for pow10).
    fun normalize_to_e18(price: u128, expo: &i64::I64): u128 {
        let neg = i64::get_is_negative(expo);
        let mag = if (neg) {
            i64::get_magnitude_if_negative(expo)
        } else {
            i64::get_magnitude_if_positive(expo)
        };
        // Different bounds for positive vs negative exponents:
        // - Negative: mag <= 18 ensures 18 - mag >= 0
        // - Positive: mag <= 20 ensures 18 + mag <= 38 (max for pow10)
        if (neg) {
            assert!(mag <= 18, E_EXPONENT_OOB);
        } else {
            assert!(mag <= 20, E_EXPONENT_OOB);
        };
        let factor = if (neg) {
            pow10(18 - mag)
        } else {
            pow10(18 + mag)
        };
        let result = price * factor;
        assert!(result / factor == price, E_NORMALIZE_OVERFLOW);
        result
    }
}
