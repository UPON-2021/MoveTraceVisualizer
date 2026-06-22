#[test_only]
module zo_oracle::core_tests {
    use sui::test_scenario;
    use zo_oracle::core;
    use zo_oracle::oracle_admin;

    /// Dummy type for testing config operations
    public struct TestSymbol has drop {}

    // ============ Config Validation Tests ============

    #[test]
    #[expected_failure(abort_code = core::E_INVALID_ENABLED_SOURCES)]
    fun test_add_config_invalid_enabled_sources_zero() {
        let mut scenario = test_scenario::begin(@0x1);
        let ctx = test_scenario::ctx(&mut scenario);

        let admin_cap = oracle_admin::new_admin_cap_for_testing(ctx);
        core::new_registry(&admin_cap, ctx);
        test_scenario::next_tx(&mut scenario, @0x1);

        let mut registry = test_scenario::take_shared<core::OracleRegistry>(&scenario);

        // enabled_sources = 0 should fail
        core::add_symbol_price_config<TestSymbol>(
            &admin_cap,
            &mut registry,
            option::none(),
            option::none(),
            0, // Invalid: no sources enabled
            1000000000000000000,
        );

        test_scenario::return_shared(registry);
        oracle_admin::destroy_admin_cap_for_testing(admin_cap);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = core::E_INVALID_ENABLED_SOURCES)]
    fun test_add_config_invalid_enabled_sources_unknown_bit() {
        let mut scenario = test_scenario::begin(@0x1);
        let ctx = test_scenario::ctx(&mut scenario);

        let admin_cap = oracle_admin::new_admin_cap_for_testing(ctx);
        core::new_registry(&admin_cap, ctx);
        test_scenario::next_tx(&mut scenario, @0x1);

        let mut registry = test_scenario::take_shared<core::OracleRegistry>(&scenario);

        // Bit 8 is not a valid source flag
        core::add_symbol_price_config<TestSymbol>(
            &admin_cap,
            &mut registry,
            option::none(),
            option::none(),
            8,
            1000000000000000000,
        );

        test_scenario::return_shared(registry);
        oracle_admin::destroy_admin_cap_for_testing(admin_cap);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = core::E_PYTH_PRO_CONFIG_REQUIRED)]
    fun test_add_config_pyth_pro_enabled_without_pro_bag_entry() {
        let mut scenario = test_scenario::begin(@0x1);
        let ctx = test_scenario::ctx(&mut scenario);

        let admin_cap = oracle_admin::new_admin_cap_for_testing(ctx);
        core::new_registry(&admin_cap, ctx);
        test_scenario::next_tx(&mut scenario, @0x1);

        let mut registry = test_scenario::take_shared<core::OracleRegistry>(&scenario);

        core::add_symbol_price_config<TestSymbol>(
            &admin_cap,
            &mut registry,
            option::none(),
            option::none(),
            core::source_pyth_pro(),
            1000000000000000000,
        );

        test_scenario::return_shared(registry);
        oracle_admin::destroy_admin_cap_for_testing(admin_cap);
        test_scenario::end(scenario);
    }

    #[test]
    fun test_add_config_valid_pyth_pro_only() {
        let mut scenario = test_scenario::begin(@0x1);
        let ctx = test_scenario::ctx(&mut scenario);

        let admin_cap = oracle_admin::new_admin_cap_for_testing(ctx);
        core::new_registry(&admin_cap, ctx);
        test_scenario::next_tx(&mut scenario, @0x1);

        let mut registry = test_scenario::take_shared<core::OracleRegistry>(&scenario);

        core::add_pyth_pro_config<TestSymbol>(&admin_cap, &mut registry, 42);
        core::add_symbol_price_config<TestSymbol>(
            &admin_cap,
            &mut registry,
            option::none(),
            option::none(),
            core::source_pyth_pro(),
            1000000000000000000,
        );

        assert!(core::has_config<TestSymbol>(&registry), 0);
        let config = core::get_config<TestSymbol>(&registry);
        assert!(!core::is_pyth_enabled(config), 1);
        assert!(!core::is_stork_enabled(config), 2);
        assert!(core::is_pyth_pro_enabled(config), 3);

        test_scenario::return_shared(registry);
        oracle_admin::destroy_admin_cap_for_testing(admin_cap);
        test_scenario::end(scenario);
    }

    #[test]
    fun test_add_config_pyth_pro_with_stork_requires_stork_id() {
        let mut scenario = test_scenario::begin(@0x1);
        let ctx = test_scenario::ctx(&mut scenario);

        let admin_cap = oracle_admin::new_admin_cap_for_testing(ctx);
        core::new_registry(&admin_cap, ctx);
        test_scenario::next_tx(&mut scenario, @0x1);

        let mut registry = test_scenario::take_shared<core::OracleRegistry>(&scenario);

        core::add_pyth_pro_config<TestSymbol>(&admin_cap, &mut registry, 1);
        let stork_id = b"ETHUSD";
        core::add_symbol_price_config<TestSymbol>(
            &admin_cap,
            &mut registry,
            option::none(),
            option::some(stork_id),
            core::source_pyth_pro() | core::source_stork(),
            1000000000000000000,
        );

        let config = core::get_config<TestSymbol>(&registry);
        assert!(core::is_pyth_pro_enabled(config), 0);
        assert!(core::is_stork_enabled(config), 1);

        test_scenario::return_shared(registry);
        oracle_admin::destroy_admin_cap_for_testing(admin_cap);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = core::E_PYTH_FEEDER_ID_REQUIRED)]
    fun test_add_config_pyth_enabled_without_feeder_id() {
        let mut scenario = test_scenario::begin(@0x1);
        let ctx = test_scenario::ctx(&mut scenario);

        let admin_cap = oracle_admin::new_admin_cap_for_testing(ctx);
        core::new_registry(&admin_cap, ctx);
        test_scenario::next_tx(&mut scenario, @0x1);

        let mut registry = test_scenario::take_shared<core::OracleRegistry>(&scenario);

        // Pyth enabled (bit 1) but no feeder ID
        core::add_symbol_price_config<TestSymbol>(
            &admin_cap,
            &mut registry,
            option::none(), // Missing required Pyth feeder ID
            option::none(),
            1, // SOURCE_PYTH enabled
            1000000000000000000,
        );

        test_scenario::return_shared(registry);
        oracle_admin::destroy_admin_cap_for_testing(admin_cap);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = core::E_STORK_FEEDER_ID_REQUIRED)]
    fun test_add_config_stork_enabled_without_feeder_id() {
        let mut scenario = test_scenario::begin(@0x1);
        let ctx = test_scenario::ctx(&mut scenario);

        let admin_cap = oracle_admin::new_admin_cap_for_testing(ctx);
        core::new_registry(&admin_cap, ctx);
        test_scenario::next_tx(&mut scenario, @0x1);

        let mut registry = test_scenario::take_shared<core::OracleRegistry>(&scenario);

        // Stork enabled (bit 2) but no feeder ID
        core::add_symbol_price_config<TestSymbol>(
            &admin_cap,
            &mut registry,
            option::none(),
            option::none(), // Missing required Stork feeder ID
            2, // SOURCE_STORK enabled
            1000000000000000000,
        );

        test_scenario::return_shared(registry);
        oracle_admin::destroy_admin_cap_for_testing(admin_cap);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = core::E_INVALID_MAX_SLIPPAGE)]
    fun test_add_config_zero_max_slippage() {
        let mut scenario = test_scenario::begin(@0x1);
        let ctx = test_scenario::ctx(&mut scenario);

        let admin_cap = oracle_admin::new_admin_cap_for_testing(ctx);
        core::new_registry(&admin_cap, ctx);
        test_scenario::next_tx(&mut scenario, @0x1);

        let mut registry = test_scenario::take_shared<core::OracleRegistry>(&scenario);

        let pyth_id = object::id_from_address(@0x123);

        // max_slippage = 0 should fail
        core::add_symbol_price_config<TestSymbol>(
            &admin_cap,
            &mut registry,
            option::some(pyth_id),
            option::none(),
            1, // SOURCE_PYTH
            0, // Invalid: zero slippage
        );

        test_scenario::return_shared(registry);
        oracle_admin::destroy_admin_cap_for_testing(admin_cap);
        test_scenario::end(scenario);
    }

    #[test]
    fun test_add_config_valid_pyth_only() {
        let mut scenario = test_scenario::begin(@0x1);
        let ctx = test_scenario::ctx(&mut scenario);

        let admin_cap = oracle_admin::new_admin_cap_for_testing(ctx);
        core::new_registry(&admin_cap, ctx);
        test_scenario::next_tx(&mut scenario, @0x1);

        let mut registry = test_scenario::take_shared<core::OracleRegistry>(&scenario);

        let pyth_id = object::id_from_address(@0x123);

        // Valid config: Pyth only
        core::add_symbol_price_config<TestSymbol>(
            &admin_cap,
            &mut registry,
            option::some(pyth_id),
            option::none(),
            1, // SOURCE_PYTH
            1000000000000000000, // 1%
        );

        assert!(core::has_config<TestSymbol>(&registry), 0);
        let config = core::get_config<TestSymbol>(&registry);
        assert!(core::is_pyth_enabled(config), 1);
        assert!(!core::is_stork_enabled(config), 2);

        test_scenario::return_shared(registry);
        oracle_admin::destroy_admin_cap_for_testing(admin_cap);
        test_scenario::end(scenario);
    }

    #[test]
    fun test_add_config_valid_stork_only() {
        let mut scenario = test_scenario::begin(@0x1);
        let ctx = test_scenario::ctx(&mut scenario);

        let admin_cap = oracle_admin::new_admin_cap_for_testing(ctx);
        core::new_registry(&admin_cap, ctx);
        test_scenario::next_tx(&mut scenario, @0x1);

        let mut registry = test_scenario::take_shared<core::OracleRegistry>(&scenario);

        let stork_id = b"BTCUSD";

        // Valid config: Stork only
        core::add_symbol_price_config<TestSymbol>(
            &admin_cap,
            &mut registry,
            option::none(),
            option::some(stork_id),
            2, // SOURCE_STORK
            1000000000000000000, // 1%
        );

        assert!(core::has_config<TestSymbol>(&registry), 0);
        let config = core::get_config<TestSymbol>(&registry);
        assert!(!core::is_pyth_enabled(config), 1);
        assert!(core::is_stork_enabled(config), 2);

        test_scenario::return_shared(registry);
        oracle_admin::destroy_admin_cap_for_testing(admin_cap);
        test_scenario::end(scenario);
    }

    #[test]
    fun test_add_config_valid_both_sources() {
        let mut scenario = test_scenario::begin(@0x1);
        let ctx = test_scenario::ctx(&mut scenario);

        let admin_cap = oracle_admin::new_admin_cap_for_testing(ctx);
        core::new_registry(&admin_cap, ctx);
        test_scenario::next_tx(&mut scenario, @0x1);

        let mut registry = test_scenario::take_shared<core::OracleRegistry>(&scenario);

        let pyth_id = object::id_from_address(@0x123);
        let stork_id = b"BTCUSD";

        // Valid config: Both sources
        core::add_symbol_price_config<TestSymbol>(
            &admin_cap,
            &mut registry,
            option::some(pyth_id),
            option::some(stork_id),
            3, // SOURCE_PYTH | SOURCE_STORK
            1000000000000000000, // 1%
        );

        assert!(core::has_config<TestSymbol>(&registry), 0);
        let config = core::get_config<TestSymbol>(&registry);
        assert!(core::is_pyth_enabled(config), 1);
        assert!(core::is_stork_enabled(config), 2);

        test_scenario::return_shared(registry);
        oracle_admin::destroy_admin_cap_for_testing(admin_cap);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = core::E_CONFIG_ALREADY_EXISTS)]
    fun test_add_config_duplicate() {
        let mut scenario = test_scenario::begin(@0x1);
        let ctx = test_scenario::ctx(&mut scenario);

        let admin_cap = oracle_admin::new_admin_cap_for_testing(ctx);
        core::new_registry(&admin_cap, ctx);
        test_scenario::next_tx(&mut scenario, @0x1);

        let mut registry = test_scenario::take_shared<core::OracleRegistry>(&scenario);

        let pyth_id = object::id_from_address(@0x123);

        // First add should succeed
        core::add_symbol_price_config<TestSymbol>(
            &admin_cap,
            &mut registry,
            option::some(pyth_id),
            option::none(),
            1,
            1000000000000000000,
        );

        // Second add for same type should fail
        core::add_symbol_price_config<TestSymbol>(
            &admin_cap,
            &mut registry,
            option::some(pyth_id),
            option::none(),
            1,
            1000000000000000000,
        );

        test_scenario::return_shared(registry);
        oracle_admin::destroy_admin_cap_for_testing(admin_cap);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = core::E_CONFIG_NOT_FOUND)]
    fun test_remove_nonexistent_config() {
        let mut scenario = test_scenario::begin(@0x1);
        let ctx = test_scenario::ctx(&mut scenario);

        let admin_cap = oracle_admin::new_admin_cap_for_testing(ctx);
        core::new_registry(&admin_cap, ctx);
        test_scenario::next_tx(&mut scenario, @0x1);

        let mut registry = test_scenario::take_shared<core::OracleRegistry>(&scenario);

        // Remove without adding should fail
        core::remove_symbol_price_config<TestSymbol>(&admin_cap, &mut registry);

        test_scenario::return_shared(registry);
        oracle_admin::destroy_admin_cap_for_testing(admin_cap);
        test_scenario::end(scenario);
    }

    #[test]
    fun test_remove_config() {
        let mut scenario = test_scenario::begin(@0x1);
        let ctx = test_scenario::ctx(&mut scenario);

        let admin_cap = oracle_admin::new_admin_cap_for_testing(ctx);
        core::new_registry(&admin_cap, ctx);
        test_scenario::next_tx(&mut scenario, @0x1);

        let mut registry = test_scenario::take_shared<core::OracleRegistry>(&scenario);

        let pyth_id = object::id_from_address(@0x123);

        core::add_symbol_price_config<TestSymbol>(
            &admin_cap,
            &mut registry,
            option::some(pyth_id),
            option::none(),
            1,
            1000000000000000000,
        );

        assert!(core::has_config<TestSymbol>(&registry), 0);

        core::remove_symbol_price_config<TestSymbol>(&admin_cap, &mut registry);

        assert!(!core::has_config<TestSymbol>(&registry), 1);

        test_scenario::return_shared(registry);
        oracle_admin::destroy_admin_cap_for_testing(admin_cap);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = core::E_INVALID_ENABLED_SOURCES)]
    fun test_update_config_invalid_enabled_sources() {
        let mut scenario = test_scenario::begin(@0x1);
        let ctx = test_scenario::ctx(&mut scenario);

        let admin_cap = oracle_admin::new_admin_cap_for_testing(ctx);
        core::new_registry(&admin_cap, ctx);
        test_scenario::next_tx(&mut scenario, @0x1);

        let mut registry = test_scenario::take_shared<core::OracleRegistry>(&scenario);

        let pyth_id = object::id_from_address(@0x123);

        // Add valid config first
        core::add_symbol_price_config<TestSymbol>(
            &admin_cap,
            &mut registry,
            option::some(pyth_id),
            option::none(),
            1,
            1000000000000000000,
        );

        // Update with invalid enabled_sources should fail
        core::update_symbol_price_config<TestSymbol>(
            &admin_cap,
            &mut registry,
            option::some(pyth_id),
            option::none(),
            0, // Invalid
            1000000000000000000,
        );

        test_scenario::return_shared(registry);
        oracle_admin::destroy_admin_cap_for_testing(admin_cap);
        test_scenario::end(scenario);
    }
}

