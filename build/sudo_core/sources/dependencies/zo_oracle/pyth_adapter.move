module zo_oracle::pyth_adapter {
    use sui::clock::{Self, Clock};

    use pyth_v1::pyth::get_price_unsafe;
    use pyth_v1::i64::{Self as pyth_i64, I64 as PythI64};
    use pyth_v1::price::{Self as pyth_price};
    use pyth_v1::price_info::{Self as price_info, PriceInfoObject as PythFeeder};

    use zo_oracle::zo_i64::{Self as i64, I64};
    use zo_oracle::core::{Self, OracleRegistry, NormalizedPrice};

    const E_PYTH_NEGATIVE_PRICE: u64 = 3;
    const E_PYTH_PRICE_STALE: u64 = 4;
    const E_PYTH_FEEDER_MISMATCH: u64 = 5;
    const E_PYTH_NOT_ENABLED: u64 = 6;
    const E_PYTH_ZERO_PRICE: u64 = 7;

    /// Fetch Pyth price on-demand for type I
    public fun get_pyth_price<I>(
        registry: &OracleRegistry,
        feeder: &PythFeeder,
        clock: &Clock,
        max_staleness_seconds: u64,
    ): NormalizedPrice {
        core::check_version(registry);
        let config = core::get_config<I>(registry);

        assert!(core::is_pyth_enabled(config), E_PYTH_NOT_ENABLED);

        let expected_id_opt = core::config_pyth_feeder_id(config);
        assert!(option::is_some(&expected_id_opt), E_PYTH_FEEDER_MISMATCH);
        let feeder_id = price_info::uid_to_inner(feeder);
        assert!(feeder_id == *option::borrow(&expected_id_opt), E_PYTH_FEEDER_MISMATCH);

        // NOTE: Using get_price_unsafe intentionally. We perform our own staleness
        // check with configurable max_staleness_seconds per symbol, rather than
        // relying on Pyth's fixed staleness threshold.
        let price = get_price_unsafe(feeder);

        let now = clock::timestamp_ms(clock) / 1000;
        let timestamp = pyth_price::get_timestamp(&price);
        // Safe staleness check that avoids overflow (instead of: timestamp + max_staleness_seconds >= now)
        assert!(now <= timestamp || now - timestamp <= max_staleness_seconds, E_PYTH_PRICE_STALE);

        let pyth_price_i64 = pyth_price::get_price(&price);
        let pyth_expo_i64 = pyth_price::get_expo(&price);
        let conf = pyth_price::get_conf(&price);

        assert!(!pyth_i64::get_is_negative(&pyth_price_i64), E_PYTH_NEGATIVE_PRICE);
        let price_val = (pyth_i64::get_magnitude_if_positive(&pyth_price_i64) as u128);
        assert!(price_val > 0, E_PYTH_ZERO_PRICE);

        let expo_i64 = convert_pyth_i64(&pyth_expo_i64);

        core::make_pyth_price(price_val, expo_i64, conf, timestamp)
    }

    fun convert_pyth_i64(pyth_i64: &PythI64): I64 {
        let negative = pyth_i64::get_is_negative(pyth_i64);
        let magnitude = if (negative) {
            pyth_i64::get_magnitude_if_negative(pyth_i64)
        } else {
            pyth_i64::get_magnitude_if_positive(pyth_i64)
        };
        i64::new(magnitude, negative)
    }
}
