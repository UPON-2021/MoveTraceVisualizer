/// Adapter for Pyth Pro (Lazer) price feeds on Sui.
///
/// Pyth Pro uses a different verification flow from standard Pyth:
/// - Verification happens in a Programmable Transaction Block (PTB) via
///   `pyth_lazer::pyth_lazer::parse_and_verify_le_ecdsa_update`, which returns a
///   verified `Update` struct.
/// - The contract receives the already-verified `Update` and extracts price data.
///
/// Each symbol's Pyth Pro feed is identified by a `u32` feed_id stored in a
/// `PythProConfig<I>` in the OracleRegistry (keyed by `PythProKey<I>`).
/// This is independent of `SymbolPriceConfig<I>`, so existing symbols remain
/// fully operational and no existing struct is modified.
module zo_oracle::pyth_pro_adapter {
    use sui::clock::{Self, Clock};

    use pyth_lazer::update::{Self as lazer_update, Update};
    use pyth_lazer::feed::{Self as lazer_feed, Feed};
    use pyth_lazer::i64::{Self as lazer_i64};
    use pyth_lazer::i16::{Self as lazer_i16};

    use zo_oracle::zo_i64::{Self as zo_i64, I64};
    use zo_oracle::core::{Self, OracleRegistry, NormalizedPrice};

    // ============ Error Codes ============

    const E_PYTH_PRO_NOT_CONFIGURED: u64 = 30;
    const E_PYTH_PRO_FEED_NOT_FOUND: u64 = 31;
    const E_PYTH_PRO_PRICE_UNAVAILABLE: u64 = 32;
    const E_PYTH_PRO_PRICE_STALE: u64 = 33;
    const E_PYTH_PRO_EXPONENT_UNAVAILABLE: u64 = 34;
    const E_PYTH_PRO_ZERO_PRICE: u64 = 35;
    const E_PYTH_PRO_NEGATIVE_PRICE: u64 = 36;

    /// Microseconds per millisecond (Lazer `Update::timestamp` is in µs; see `timestampUs` in Pyth Pro payloads).
    const MICROSECONDS_PER_MILLISECOND: u64 = 1_000;
    /// Microseconds per second (`publish_time` is stored in seconds).
    const MICROSECONDS_PER_SECOND: u64 = 1_000_000;
    /// Maximum clock skew tolerance for future-dated Lazer timestamps (30 seconds, in µs).
    const MAX_FUTURE_TOLERANCE_US: u64 = 30_000_000;

    /// Extract a validated `NormalizedPrice` for type `I` from a Pyth Lazer `Update`.
    ///
    /// The `Update` must have been produced by `parse_and_verify_le_ecdsa_update`
    /// earlier in the same PTB — this function trusts that signature verification
    /// has already been performed.
    ///
    /// - `max_staleness_ms`: maximum acceptable age of the update in milliseconds.
    ///   Lazer `Update::timestamp` is microseconds (`timestampUs`); compared against `clock::timestamp_ms`.
    ///
    /// Returns a `NormalizedPrice` with `source = SOURCE_PYTH_PRO` and
    /// `publish_time` in seconds (for consistency with the rest of the oracle system).
    public fun get_pyth_pro_price<I>(
        registry: &OracleRegistry,
        update: &Update,
        clock: &Clock,
        max_staleness_ms: u64,
    ): NormalizedPrice {
        core::check_version(registry);

        // Verify that a Pyth Pro config exists for this symbol type.
        assert!(core::has_pyth_pro_config<I>(registry), E_PYTH_PRO_NOT_CONFIGURED);
        let config = core::get_pyth_pro_config<I>(registry);
        let expected_feed_id = core::pyth_pro_config_feed_id(config);

        // Validate update staleness (Lazer stream timestamp is Unix µs, not ms).
        let update_ts_us = lazer_update::timestamp(update);
        let now_ms = clock::timestamp_ms(clock);
        let now_us = now_ms * MICROSECONDS_PER_MILLISECOND;
        let max_staleness_us = max_staleness_ms * MICROSECONDS_PER_MILLISECOND;
        // Reject updates timestamped too far in the future (clock skew bound).
        assert!(update_ts_us <= now_us + MAX_FUTURE_TOLERANCE_US, E_PYTH_PRO_PRICE_STALE);
        // Reject updates that are too old (safe subtraction avoids underflow).
        assert!(
            now_us <= update_ts_us || now_us - update_ts_us <= max_staleness_us,
            E_PYTH_PRO_PRICE_STALE,
        );

        // Find the feed matching our expected feed_id.
        let feeds = lazer_update::feeds_ref(update);
        let feed_opt = find_feed(feeds, expected_feed_id);
        assert!(option::is_some(&feed_opt), E_PYTH_PRO_FEED_NOT_FOUND);
        let feed = option::borrow(&feed_opt);

        // Extract exponent — must be present (was requested in the subscription).
        let expo_opt = lazer_feed::exponent(feed);
        assert!(option::is_some(&expo_opt), E_PYTH_PRO_EXPONENT_UNAVAILABLE);
        let lazer_expo = *option::borrow(&expo_opt);
        let expo = convert_lazer_i16_to_zo_i64(&lazer_expo);

        // Extract price — outer Option: was property requested; inner Option: value available.
        let price_outer = lazer_feed::price(feed);
        assert!(option::is_some(&price_outer), E_PYTH_PRO_PRICE_UNAVAILABLE);
        let price_inner = *option::borrow(&price_outer);
        assert!(option::is_some(&price_inner), E_PYTH_PRO_PRICE_UNAVAILABLE);
        let lazer_price_i64 = *option::borrow(&price_inner);

        assert!(!lazer_i64::get_is_negative(&lazer_price_i64), E_PYTH_PRO_NEGATIVE_PRICE);
        let price_val = (lazer_i64::get_magnitude_if_positive(&lazer_price_i64) as u128);
        assert!(price_val > 0, E_PYTH_PRO_ZERO_PRICE);

        // Extract confidence — treat as 0 if unavailable (non-fatal).
        let conf_val = extract_confidence(feed);

        // publish_time stored in seconds for consistency with other oracle sources.
        let publish_time_sec = update_ts_us / MICROSECONDS_PER_SECOND;

        core::make_pyth_pro_price(price_val, expo, conf_val, publish_time_sec)
    }

    /// Compatibility wrapper for callers that use `pyth_lazer::update_v2::Update`.
    public(package) fun get_pyth_pro_price_v2<I>(
        registry: &OracleRegistry,
        update: &pyth_lazer::update_v2::Update,
        clock: &Clock,
        max_staleness_ms: u64,
    ): NormalizedPrice {
        core::check_version(registry);

        assert!(core::has_pyth_pro_config<I>(registry), E_PYTH_PRO_NOT_CONFIGURED);
        let config = core::get_pyth_pro_config<I>(registry);
        let expected_feed_id = core::pyth_pro_config_feed_id(config);

        let update_ts_us = pyth_lazer::update_v2::timestamp(update);
        let now_ms = clock::timestamp_ms(clock);
        let now_us = now_ms * MICROSECONDS_PER_MILLISECOND;
        let max_staleness_us = max_staleness_ms * MICROSECONDS_PER_MILLISECOND;
        assert!(update_ts_us <= now_us + MAX_FUTURE_TOLERANCE_US, E_PYTH_PRO_PRICE_STALE);
        assert!(
            now_us <= update_ts_us || now_us - update_ts_us <= max_staleness_us,
            E_PYTH_PRO_PRICE_STALE,
        );

        let feeds = pyth_lazer::update_v2::feeds_ref(update);
        let feed_opt = find_feed(feeds, expected_feed_id);
        assert!(option::is_some(&feed_opt), E_PYTH_PRO_FEED_NOT_FOUND);
        let feed = option::borrow(&feed_opt);

        let expo_opt = lazer_feed::exponent(feed);
        assert!(option::is_some(&expo_opt), E_PYTH_PRO_EXPONENT_UNAVAILABLE);
        let lazer_expo = *option::borrow(&expo_opt);
        let expo = convert_lazer_i16_to_zo_i64(&lazer_expo);

        let price_outer = lazer_feed::price(feed);
        assert!(option::is_some(&price_outer), E_PYTH_PRO_PRICE_UNAVAILABLE);
        let price_inner = *option::borrow(&price_outer);
        assert!(option::is_some(&price_inner), E_PYTH_PRO_PRICE_UNAVAILABLE);
        let lazer_price_i64 = *option::borrow(&price_inner);

        assert!(!lazer_i64::get_is_negative(&lazer_price_i64), E_PYTH_PRO_NEGATIVE_PRICE);
        let price_val = (lazer_i64::get_magnitude_if_positive(&lazer_price_i64) as u128);
        assert!(price_val > 0, E_PYTH_PRO_ZERO_PRICE);

        let conf_val = extract_confidence(feed);
        let publish_time_sec = update_ts_us / MICROSECONDS_PER_SECOND;
        core::make_pyth_pro_price(price_val, expo, conf_val, publish_time_sec)
    }

    /// Scan the feeds vector for the one matching `target_feed_id`.
    /// Returns `Some(Feed)` if found, `None` otherwise.
    fun find_feed(
        feeds: &vector<Feed>,
        target_feed_id: u32,
    ): Option<Feed> {
        let len = vector::length(feeds);
        let mut i = 0;
        while (i < len) {
            let feed = vector::borrow(feeds, i);
            if (lazer_feed::feed_id(feed) == target_feed_id) {
                return option::some(*feed)
            };
            i = i + 1;
        };
        option::none()
    }

    /// Extract the confidence value from a feed as u64.
    /// Returns 0 if the confidence property was not requested or has no value.
    fun extract_confidence(feed: &Feed): u64 {
        let conf_outer = lazer_feed::confidence(feed);
        if (!option::is_some(&conf_outer)) {
            return 0
        };
        let conf_inner = *option::borrow(&conf_outer);
        if (!option::is_some(&conf_inner)) {
            return 0
        };
        let lazer_conf = *option::borrow(&conf_inner);
        if (lazer_i64::get_is_negative(&lazer_conf)) {
            return 0
        };
        lazer_i64::get_magnitude_if_positive(&lazer_conf)
    }

    /// Convert a Pyth Lazer I16 exponent to a zo_oracle I64 exponent.
    /// Exponents are typically small negative integers (e.g. -8 for 8 decimal places).
    fun convert_lazer_i16_to_zo_i64(lazer_i16: &lazer_i16::I16): I64 {
        let negative = lazer_i16::get_is_negative(lazer_i16);
        let magnitude = if (negative) {
            (lazer_i16::get_magnitude_if_negative(lazer_i16) as u64)
        } else {
            (lazer_i16::get_magnitude_if_positive(lazer_i16) as u64)
        };
        zo_i64::new(magnitude, negative)
    }
}
