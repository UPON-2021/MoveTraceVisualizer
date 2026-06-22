module zo_oracle::stork_adapter {
    use sui::clock::{Self, Clock};

    use stork::state::StorkState;
    use stork::stork;
    use stork::temporal_numeric_value::{Self, TemporalNumericValue};
    use stork::i128::{Self as stork_i128};

    use zo_oracle::zo_i64::{Self as i64, I64};
    use zo_oracle::core::{Self, OracleRegistry, NormalizedPrice};

    const E_STORK_NOT_ENABLED: u64 = 8;
    const E_STORK_FEEDER_NOT_CONFIGURED: u64 = 9;
    const E_STORK_PRICE_STALE: u64 = 10;
    const E_STORK_NEGATIVE_PRICE: u64 = 11;
    const E_STORK_ZERO_PRICE: u64 = 12;

    const STORK_EXPONENT: u64 = 18;

    /// Fetch Stork price on-demand for type I
    public fun get_stork_price<I>(
        registry: &OracleRegistry,
        stork_state: &StorkState,
        clock: &Clock,
        max_staleness_seconds: u64,
    ): NormalizedPrice {
        core::check_version(registry);
        let config = core::get_config<I>(registry);

        assert!(core::is_stork_enabled(config), E_STORK_NOT_ENABLED);

        let feed_id_opt = core::config_stork_feeder_id(config);
        assert!(option::is_some(&feed_id_opt), E_STORK_FEEDER_NOT_CONFIGURED);
        let feed_id = *option::borrow(&feed_id_opt);

        // NOTE: Using get_temporal_numeric_value_unchecked intentionally. We perform our own
        // staleness check with configurable max_staleness_seconds per symbol, rather than
        // relying on Stork's default staleness threshold.
        let v = stork::get_temporal_numeric_value_unchecked(stork_state, feed_id);

        let now = clock::timestamp_ms(clock) / 1000;
        let timestamp_ns = temporal_numeric_value::get_timestamp_ns(&v);
        let publish_time = timestamp_ns / 1_000_000_000;
        // Safe staleness check that avoids overflow (instead of: publish_time + max_staleness_seconds >= now)
        assert!(now <= publish_time || now - publish_time <= max_staleness_seconds, E_STORK_PRICE_STALE);

        normalize_stork_value(&v)
    }

    fun normalize_stork_value(v: &TemporalNumericValue): NormalizedPrice {
        let timestamp_ns = temporal_numeric_value::get_timestamp_ns(v);
        let publish_time: u64 = timestamp_ns / 1_000_000_000;

        let quantized_i128 = temporal_numeric_value::get_quantized_value(v);

        assert!(!stork_i128::is_negative(&quantized_i128), E_STORK_NEGATIVE_PRICE);
        let quantized_value = stork_i128::get_magnitude_if_positive(&quantized_i128);
        // Use separate error code for zero price (semantically different from negative)
        assert!(quantized_value > 0, E_STORK_ZERO_PRICE);

        let price: u128 = quantized_value;
        // NOTE: Stork uses fixed 18 decimal places. This matches Stork's current implementation.
        // If Stork changes this, this constant would need to be updated.
        let expo: I64 = i64::new(STORK_EXPONENT, true); // -18

        core::make_stork_price(price, expo, 0, publish_time)
    }
}
