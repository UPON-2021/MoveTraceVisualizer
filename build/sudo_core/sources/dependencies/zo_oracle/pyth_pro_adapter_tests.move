#[test_only]
module zo_oracle::pyth_pro_adapter_tests {
    use sui::clock;
    use sui::test_scenario;

    use pyth_lazer::i64 as lazer_i64;
    use pyth_lazer::i16 as lazer_i16;
    use pyth_lazer::feed as lazer_feed;
    use pyth_lazer::update as lazer_update;

    use zo_oracle::zo_i64;
    use zo_oracle::core;
    use zo_oracle::oracle_admin;
    use zo_oracle::pyth_pro_adapter;

    // ============ Constants ============

    const FEED_ID: u32 = 42;
    const OTHER_FEED_ID: u32 = 99;
    /// Clock timestamp used as "now" across tests (ms, for `clock::set_for_testing`).
    const NOW_MS: u64 = 1_000_000_000_000;
    /// Lazer `Update::timestamp` is microseconds (`timestampUs`); align with `NOW_MS`.
    const NOW_US: u64 = 1_000_000_000_000_000;
    /// A staleness window that leaves room for both fresh and stale scenarios.
    const MAX_STALENESS_MS: u64 = 5_000;
    /// BTC-style price: 30000.00000000 with exponent -8.
    const PRICE_30000_RAW: u64 = 30_000_00_000_000; // 3_000_000_000_000
    const EXPO_MAG: u16 = 8;

    public struct TestSymbol has drop {}

    // ============ Helpers ============

    /// Build a Feed with a positive price and negative exponent.
    fun make_feed(
        feed_id: u32,
        price_val: u64,
        expo_mag: u16,
        expo_neg: bool,
        conf_val: Option<u64>,
    ): lazer_feed::Feed {
        let price = option::some(option::some(lazer_i64::new(price_val, false)));
        let expo = option::some(lazer_i16::new(expo_mag, expo_neg));
        let conf = if (option::is_some(&conf_val)) {
            let v = *option::borrow(&conf_val);
            option::some(option::some(lazer_i64::new(v, false)))
        } else {
            option::none()
        };
        lazer_feed::new_for_testing(feed_id, price, expo, conf)
    }

    /// Build a Feed with price outer-None (property not requested).
    fun make_feed_price_outer_none(feed_id: u32): lazer_feed::Feed {
        let expo = option::some(lazer_i16::new(EXPO_MAG, true));
        lazer_feed::new_for_testing(feed_id, option::none(), expo, option::none())
    }

    /// Build a Feed with price inner-None (property requested but no value).
    fun make_feed_price_inner_none(feed_id: u32): lazer_feed::Feed {
        let expo = option::some(lazer_i16::new(EXPO_MAG, true));
        lazer_feed::new_for_testing(feed_id, option::some(option::none()), expo, option::none())
    }

    /// Build a Feed with a negative price.
    fun make_feed_negative_price(feed_id: u32): lazer_feed::Feed {
        let price = option::some(option::some(lazer_i64::new(1, true)));
        let expo = option::some(lazer_i16::new(EXPO_MAG, true));
        lazer_feed::new_for_testing(feed_id, price, expo, option::none())
    }

    /// Build a Feed with exponent absent (property not requested).
    fun make_feed_no_exponent(feed_id: u32): lazer_feed::Feed {
        let price = option::some(option::some(lazer_i64::new(PRICE_30000_RAW, false)));
        lazer_feed::new_for_testing(feed_id, price, option::none(), option::none())
    }

    // ============ Tests ============

    #[test]
    #[expected_failure(abort_code = pyth_pro_adapter::E_PYTH_PRO_NOT_CONFIGURED)]
    fun test_not_configured() {
        let mut scenario = test_scenario::begin(@0x1);
        let ctx = test_scenario::ctx(&mut scenario);
        let admin_cap = oracle_admin::new_admin_cap_for_testing(ctx);
        core::new_registry(&admin_cap, ctx);
        test_scenario::next_tx(&mut scenario, @0x1);

        let registry = test_scenario::take_shared<core::OracleRegistry>(&scenario);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        let feed = make_feed(FEED_ID, PRICE_30000_RAW, EXPO_MAG, true, option::none());
        let update = lazer_update::new_for_testing(NOW_US, vector[feed]);

        // No PythProConfig for TestSymbol → must abort.
        pyth_pro_adapter::get_pyth_pro_price<TestSymbol>(&registry, &update, &clock, MAX_STALENESS_MS);

        clock::destroy_for_testing(clock);
        test_scenario::return_shared(registry);
        oracle_admin::destroy_admin_cap_for_testing(admin_cap);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = pyth_pro_adapter::E_PYTH_PRO_PRICE_STALE)]
    fun test_price_stale() {
        let mut scenario = test_scenario::begin(@0x1);
        let ctx = test_scenario::ctx(&mut scenario);
        let admin_cap = oracle_admin::new_admin_cap_for_testing(ctx);
        core::new_registry(&admin_cap, ctx);
        test_scenario::next_tx(&mut scenario, @0x1);

        let mut registry = test_scenario::take_shared<core::OracleRegistry>(&scenario);
        core::add_pyth_pro_config<TestSymbol>(&admin_cap, &mut registry, FEED_ID);

        let mut clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        clock::set_for_testing(&mut clock, NOW_MS);

        let feed = make_feed(FEED_ID, PRICE_30000_RAW, EXPO_MAG, true, option::none());
        // Update is 10 seconds old, window is 5 seconds → stale.
        let stale_ts = NOW_US - 10_000_000;
        let update = lazer_update::new_for_testing(stale_ts, vector[feed]);

        pyth_pro_adapter::get_pyth_pro_price<TestSymbol>(&registry, &update, &clock, MAX_STALENESS_MS);

        clock::destroy_for_testing(clock);
        test_scenario::return_shared(registry);
        oracle_admin::destroy_admin_cap_for_testing(admin_cap);
        test_scenario::end(scenario);
    }

    #[test]
    fun test_price_future_within_tolerance() {
        let mut scenario = test_scenario::begin(@0x1);
        let ctx = test_scenario::ctx(&mut scenario);
        let admin_cap = oracle_admin::new_admin_cap_for_testing(ctx);
        core::new_registry(&admin_cap, ctx);
        test_scenario::next_tx(&mut scenario, @0x1);

        let mut registry = test_scenario::take_shared<core::OracleRegistry>(&scenario);
        core::add_pyth_pro_config<TestSymbol>(&admin_cap, &mut registry, FEED_ID);

        let mut clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        clock::set_for_testing(&mut clock, NOW_MS);

        let feed = make_feed(FEED_ID, PRICE_30000_RAW, EXPO_MAG, true, option::none());
        // 25 seconds into the future — within the 30-second tolerance.
        let future_ts = NOW_US + 25_000_000;
        let update = lazer_update::new_for_testing(future_ts, vector[feed]);

        let price = pyth_pro_adapter::get_pyth_pro_price<TestSymbol>(
            &registry, &update, &clock, MAX_STALENESS_MS,
        );
        assert!(core::price(&price) == (PRICE_30000_RAW as u128), 0);

        clock::destroy_for_testing(clock);
        test_scenario::return_shared(registry);
        oracle_admin::destroy_admin_cap_for_testing(admin_cap);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = pyth_pro_adapter::E_PYTH_PRO_PRICE_STALE)]
    fun test_price_future_beyond_tolerance() {
        let mut scenario = test_scenario::begin(@0x1);
        let ctx = test_scenario::ctx(&mut scenario);
        let admin_cap = oracle_admin::new_admin_cap_for_testing(ctx);
        core::new_registry(&admin_cap, ctx);
        test_scenario::next_tx(&mut scenario, @0x1);

        let mut registry = test_scenario::take_shared<core::OracleRegistry>(&scenario);
        core::add_pyth_pro_config<TestSymbol>(&admin_cap, &mut registry, FEED_ID);

        let mut clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        clock::set_for_testing(&mut clock, NOW_MS);

        let feed = make_feed(FEED_ID, PRICE_30000_RAW, EXPO_MAG, true, option::none());
        // 31 seconds into the future — beyond the 30-second tolerance.
        let future_ts = NOW_US + 31_000_000;
        let update = lazer_update::new_for_testing(future_ts, vector[feed]);

        pyth_pro_adapter::get_pyth_pro_price<TestSymbol>(&registry, &update, &clock, MAX_STALENESS_MS);

        clock::destroy_for_testing(clock);
        test_scenario::return_shared(registry);
        oracle_admin::destroy_admin_cap_for_testing(admin_cap);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = pyth_pro_adapter::E_PYTH_PRO_FEED_NOT_FOUND)]
    fun test_feed_not_found() {
        let mut scenario = test_scenario::begin(@0x1);
        let ctx = test_scenario::ctx(&mut scenario);
        let admin_cap = oracle_admin::new_admin_cap_for_testing(ctx);
        core::new_registry(&admin_cap, ctx);
        test_scenario::next_tx(&mut scenario, @0x1);

        let mut registry = test_scenario::take_shared<core::OracleRegistry>(&scenario);
        core::add_pyth_pro_config<TestSymbol>(&admin_cap, &mut registry, FEED_ID);

        let mut clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        clock::set_for_testing(&mut clock, NOW_MS);

        // Feed list contains a different feed_id.
        let feed = make_feed(OTHER_FEED_ID, PRICE_30000_RAW, EXPO_MAG, true, option::none());
        let update = lazer_update::new_for_testing(NOW_US, vector[feed]);

        pyth_pro_adapter::get_pyth_pro_price<TestSymbol>(&registry, &update, &clock, MAX_STALENESS_MS);

        clock::destroy_for_testing(clock);
        test_scenario::return_shared(registry);
        oracle_admin::destroy_admin_cap_for_testing(admin_cap);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = pyth_pro_adapter::E_PYTH_PRO_EXPONENT_UNAVAILABLE)]
    fun test_exponent_unavailable() {
        let mut scenario = test_scenario::begin(@0x1);
        let ctx = test_scenario::ctx(&mut scenario);
        let admin_cap = oracle_admin::new_admin_cap_for_testing(ctx);
        core::new_registry(&admin_cap, ctx);
        test_scenario::next_tx(&mut scenario, @0x1);

        let mut registry = test_scenario::take_shared<core::OracleRegistry>(&scenario);
        core::add_pyth_pro_config<TestSymbol>(&admin_cap, &mut registry, FEED_ID);

        let mut clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        clock::set_for_testing(&mut clock, NOW_MS);

        let feed = make_feed_no_exponent(FEED_ID);
        let update = lazer_update::new_for_testing(NOW_US, vector[feed]);

        pyth_pro_adapter::get_pyth_pro_price<TestSymbol>(&registry, &update, &clock, MAX_STALENESS_MS);

        clock::destroy_for_testing(clock);
        test_scenario::return_shared(registry);
        oracle_admin::destroy_admin_cap_for_testing(admin_cap);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = pyth_pro_adapter::E_PYTH_PRO_PRICE_UNAVAILABLE)]
    fun test_price_outer_none() {
        let mut scenario = test_scenario::begin(@0x1);
        let ctx = test_scenario::ctx(&mut scenario);
        let admin_cap = oracle_admin::new_admin_cap_for_testing(ctx);
        core::new_registry(&admin_cap, ctx);
        test_scenario::next_tx(&mut scenario, @0x1);

        let mut registry = test_scenario::take_shared<core::OracleRegistry>(&scenario);
        core::add_pyth_pro_config<TestSymbol>(&admin_cap, &mut registry, FEED_ID);

        let mut clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        clock::set_for_testing(&mut clock, NOW_MS);

        let feed = make_feed_price_outer_none(FEED_ID);
        let update = lazer_update::new_for_testing(NOW_US, vector[feed]);

        pyth_pro_adapter::get_pyth_pro_price<TestSymbol>(&registry, &update, &clock, MAX_STALENESS_MS);

        clock::destroy_for_testing(clock);
        test_scenario::return_shared(registry);
        oracle_admin::destroy_admin_cap_for_testing(admin_cap);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = pyth_pro_adapter::E_PYTH_PRO_PRICE_UNAVAILABLE)]
    fun test_price_inner_none() {
        let mut scenario = test_scenario::begin(@0x1);
        let ctx = test_scenario::ctx(&mut scenario);
        let admin_cap = oracle_admin::new_admin_cap_for_testing(ctx);
        core::new_registry(&admin_cap, ctx);
        test_scenario::next_tx(&mut scenario, @0x1);

        let mut registry = test_scenario::take_shared<core::OracleRegistry>(&scenario);
        core::add_pyth_pro_config<TestSymbol>(&admin_cap, &mut registry, FEED_ID);

        let mut clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        clock::set_for_testing(&mut clock, NOW_MS);

        let feed = make_feed_price_inner_none(FEED_ID);
        let update = lazer_update::new_for_testing(NOW_US, vector[feed]);

        pyth_pro_adapter::get_pyth_pro_price<TestSymbol>(&registry, &update, &clock, MAX_STALENESS_MS);

        clock::destroy_for_testing(clock);
        test_scenario::return_shared(registry);
        oracle_admin::destroy_admin_cap_for_testing(admin_cap);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = pyth_pro_adapter::E_PYTH_PRO_NEGATIVE_PRICE)]
    fun test_negative_price() {
        let mut scenario = test_scenario::begin(@0x1);
        let ctx = test_scenario::ctx(&mut scenario);
        let admin_cap = oracle_admin::new_admin_cap_for_testing(ctx);
        core::new_registry(&admin_cap, ctx);
        test_scenario::next_tx(&mut scenario, @0x1);

        let mut registry = test_scenario::take_shared<core::OracleRegistry>(&scenario);
        core::add_pyth_pro_config<TestSymbol>(&admin_cap, &mut registry, FEED_ID);

        let mut clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        clock::set_for_testing(&mut clock, NOW_MS);

        let feed = make_feed_negative_price(FEED_ID);
        let update = lazer_update::new_for_testing(NOW_US, vector[feed]);

        pyth_pro_adapter::get_pyth_pro_price<TestSymbol>(&registry, &update, &clock, MAX_STALENESS_MS);

        clock::destroy_for_testing(clock);
        test_scenario::return_shared(registry);
        oracle_admin::destroy_admin_cap_for_testing(admin_cap);
        test_scenario::end(scenario);
    }

    #[test]
    fun test_successful_extraction() {
        let mut scenario = test_scenario::begin(@0x1);
        let ctx = test_scenario::ctx(&mut scenario);
        let admin_cap = oracle_admin::new_admin_cap_for_testing(ctx);
        core::new_registry(&admin_cap, ctx);
        test_scenario::next_tx(&mut scenario, @0x1);

        let mut registry = test_scenario::take_shared<core::OracleRegistry>(&scenario);
        core::add_pyth_pro_config<TestSymbol>(&admin_cap, &mut registry, FEED_ID);

        let mut clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        clock::set_for_testing(&mut clock, NOW_MS);

        let conf_raw: u64 = 500_000_000;
        let feed = make_feed(FEED_ID, PRICE_30000_RAW, EXPO_MAG, true, option::some(conf_raw));
        let update = lazer_update::new_for_testing(NOW_US, vector[feed]);

        let price = pyth_pro_adapter::get_pyth_pro_price<TestSymbol>(
            &registry, &update, &clock, MAX_STALENESS_MS,
        );

        assert!(core::price(&price) == (PRICE_30000_RAW as u128), 0);
        assert!(core::conf(&price) == conf_raw, 1);
        assert!(core::publish_time(&price) == NOW_MS / 1000, 2);
        assert!(core::source(&price) == core::source_pyth_pro(), 3);

        let expo = core::expo(&price);
        assert!(zo_i64::get_is_negative(&expo), 4);
        assert!(zo_i64::get_magnitude_if_negative(&expo) == (EXPO_MAG as u64), 5);

        clock::destroy_for_testing(clock);
        test_scenario::return_shared(registry);
        oracle_admin::destroy_admin_cap_for_testing(admin_cap);
        test_scenario::end(scenario);
    }

    #[test]
    fun test_confidence_absent_defaults_zero() {
        let mut scenario = test_scenario::begin(@0x1);
        let ctx = test_scenario::ctx(&mut scenario);
        let admin_cap = oracle_admin::new_admin_cap_for_testing(ctx);
        core::new_registry(&admin_cap, ctx);
        test_scenario::next_tx(&mut scenario, @0x1);

        let mut registry = test_scenario::take_shared<core::OracleRegistry>(&scenario);
        core::add_pyth_pro_config<TestSymbol>(&admin_cap, &mut registry, FEED_ID);

        let mut clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        clock::set_for_testing(&mut clock, NOW_MS);

        let feed = make_feed(FEED_ID, PRICE_30000_RAW, EXPO_MAG, true, option::none());
        let update = lazer_update::new_for_testing(NOW_US, vector[feed]);

        let price = pyth_pro_adapter::get_pyth_pro_price<TestSymbol>(
            &registry, &update, &clock, MAX_STALENESS_MS,
        );
        assert!(core::conf(&price) == 0, 0);

        clock::destroy_for_testing(clock);
        test_scenario::return_shared(registry);
        oracle_admin::destroy_admin_cap_for_testing(admin_cap);
        test_scenario::end(scenario);
    }

    #[test]
    fun test_positive_exponent_conversion() {
        let mut scenario = test_scenario::begin(@0x1);
        let ctx = test_scenario::ctx(&mut scenario);
        let admin_cap = oracle_admin::new_admin_cap_for_testing(ctx);
        core::new_registry(&admin_cap, ctx);
        test_scenario::next_tx(&mut scenario, @0x1);

        let mut registry = test_scenario::take_shared<core::OracleRegistry>(&scenario);
        core::add_pyth_pro_config<TestSymbol>(&admin_cap, &mut registry, FEED_ID);

        let mut clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        clock::set_for_testing(&mut clock, NOW_MS);

        // Positive exponent (expo_neg = false, mag = 2) → +2.
        let feed = make_feed(FEED_ID, PRICE_30000_RAW, 2, false, option::none());
        let update = lazer_update::new_for_testing(NOW_US, vector[feed]);

        let price = pyth_pro_adapter::get_pyth_pro_price<TestSymbol>(
            &registry, &update, &clock, MAX_STALENESS_MS,
        );

        let expo = core::expo(&price);
        assert!(!zo_i64::get_is_negative(&expo), 0);
        assert!(zo_i64::get_magnitude_if_positive(&expo) == 2, 1);

        clock::destroy_for_testing(clock);
        test_scenario::return_shared(registry);
        oracle_admin::destroy_admin_cap_for_testing(admin_cap);
        test_scenario::end(scenario);
    }
}
