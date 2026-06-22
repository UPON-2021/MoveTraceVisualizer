module zo_oracle::core {
    use sui::bag::{Self, Bag};
    use zo_oracle::zo_i64::I64;
    use zo_oracle::oracle_admin::AdminCap;

    // ============ Constants ============

    const PACKAGE_VERSION: u64 = 2;

    const SOURCE_PYTH: u8 = 1;
    const SOURCE_STORK: u8 = 2;
    const SOURCE_PYTH_PRO: u8 = 4;
    const PRICE_DEVIATION_SCALE: u128 = 1000000000000000000; // 1e18

    // ============ Error Codes ============

    const E_CONFIG_NOT_FOUND: u64 = 1;
    const E_CONFIG_ALREADY_EXISTS: u64 = 2;
    const E_INVALID_ENABLED_SOURCES: u64 = 19;
    const E_PYTH_FEEDER_ID_REQUIRED: u64 = 20;
    const E_STORK_FEEDER_ID_REQUIRED: u64 = 21;
    const E_INVALID_MAX_SLIPPAGE: u64 = 22;
    const E_VERSION_MISMATCH: u64 = 23;
    const E_PYTH_PRO_CONFIG_NOT_FOUND: u64 = 24;
    const E_PYTH_PRO_CONFIG_ALREADY_EXISTS: u64 = 25;
    /// `SOURCE_PYTH_PRO` is set in `enabled_sources` but no `PythProConfig<I>` was added for this symbol.
    const E_PYTH_PRO_CONFIG_REQUIRED: u64 = 26;

    /// Bitmask of all supported `enabled_sources` flags (Pyth, Stork, Pyth Pro).
    const ALL_SOURCE_FLAGS: u8 = SOURCE_PYTH | SOURCE_STORK | SOURCE_PYTH_PRO;

    // ============ Structs ============

    /// Type-based key for storing configs in Bag
    public struct TypeKey<phantom I> has copy, drop, store {}

    /// Type-based key for storing Pyth Pro (Lazer) configs in Bag
    public struct PythProKey<phantom I> has copy, drop, store {}

    /// Configuration for a price feed, keyed by phantom type I
    public struct SymbolPriceConfig<phantom I> has store {
        pyth_feeder_id: Option<ID>,
        stork_feeder_id: Option<vector<u8>>,
        enabled_sources: u8,
        max_slippage: u64,
    }

    /// Configuration for a Pyth Pro (Lazer) price feed, keyed by phantom type I.
    /// Stored in OracleRegistry.configs alongside SymbolPriceConfig using PythProKey.
    /// This is upgrade-compatible: adding new key/value pairs to the Bag does not
    /// affect existing SymbolPriceConfig entries.
    public struct PythProConfig<phantom I> has store {
        /// Pyth Lazer numeric feed ID (e.g. 1 for BTC/USD, 2 for ETH/USD).
        feed_id: u32,
    }

    /// Normalized price format
    public struct NormalizedPrice has copy, drop, store {
        price: u128,
        expo: I64,
        conf: u64,
        publish_time: u64,
        source: u8,
    }

    // ============ Events ============

    /// Emitted when a new price config is added
    public struct ConfigAdded<phantom I> has copy, drop {
        enabled_sources: u8,
        max_slippage: u64,
    }

    /// Emitted when a price config is updated
    public struct ConfigUpdated<phantom I> has copy, drop {
        enabled_sources: u8,
        max_slippage: u64,
    }

    /// Emitted when a price config is removed
    public struct ConfigRemoved<phantom I> has copy, drop {}

    /// Emitted when a Pyth Pro config is added
    public struct PythProConfigAdded<phantom I> has copy, drop {
        feed_id: u32,
    }

    /// Emitted when a Pyth Pro config is updated
    public struct PythProConfigUpdated<phantom I> has copy, drop {
        feed_id: u32,
    }

    /// Emitted when a Pyth Pro config is removed
    public struct PythProConfigRemoved<phantom I> has copy, drop {}

    /// Registry object
    public struct OracleRegistry has key {
        id: UID,
        version: u64,
        configs: Bag,
    }

    // ============ Registry Creation ============

    public fun new_registry(
        _admin_cap: &AdminCap,
        ctx: &mut TxContext,
    ) {
        let registry = OracleRegistry {
            id: object::new(ctx),
            version: PACKAGE_VERSION,
            configs: bag::new(ctx),
        };
        transfer::share_object(registry);
    }

    // ============ Version Control ============

    /// Check that package version >= registry version.
    /// This ensures the running code is compatible with the registry format.
    /// Older package versions cannot operate on newer registry versions.
    public fun check_version(registry: &OracleRegistry) {
        assert!(PACKAGE_VERSION >= registry.version, E_VERSION_MISMATCH);
    }

    /// Migrate registry to the current package version.
    /// Can only upgrade (version can only increase).
    public fun migrate_version(
        _admin_cap: &AdminCap,
        registry: &mut OracleRegistry,
    ) {
        assert!(PACKAGE_VERSION >= registry.version, E_VERSION_MISMATCH);
        registry.version = PACKAGE_VERSION;
    }

    // ============ Admin Functions ============

    /// Validate config parameters before creating or updating a config.
    /// - enabled_sources must be non-zero and only use bits in `ALL_SOURCE_FLAGS` (at least one source enabled)
    /// - If Pyth is enabled, pyth_feeder_id must be provided
    /// - If Stork is enabled, stork_feeder_id must be provided
    /// - Pyth Pro (`SOURCE_PYTH_PRO`) requires a separate `PythProConfig<I>` in the registry (checked by callers)
    /// - max_slippage must be > 0 and <= PRICE_DEVIATION_SCALE (100%)
    fun validate_config(
        pyth_feeder_id: &Option<ID>,
        stork_feeder_id: &Option<vector<u8>>,
        enabled_sources: u8,
        max_slippage: u64,
    ) {
        assert!(enabled_sources != 0, E_INVALID_ENABLED_SOURCES);
        assert!(enabled_sources == (enabled_sources & ALL_SOURCE_FLAGS), E_INVALID_ENABLED_SOURCES);

        // If Pyth enabled, feeder ID required
        if ((enabled_sources & SOURCE_PYTH) == SOURCE_PYTH) {
            assert!(option::is_some(pyth_feeder_id), E_PYTH_FEEDER_ID_REQUIRED);
        };

        // If Stork enabled, feeder ID required
        if ((enabled_sources & SOURCE_STORK) == SOURCE_STORK) {
            assert!(option::is_some(stork_feeder_id), E_STORK_FEEDER_ID_REQUIRED);
        };

        // max_slippage must be > 0 and reasonable (< 100% = 1e18)
        assert!(max_slippage > 0 && max_slippage <= (PRICE_DEVIATION_SCALE as u64), E_INVALID_MAX_SLIPPAGE);
    }

    /// If Pyth Pro is enabled in `enabled_sources`, a `PythProConfig<I>` entry must exist in the registry bag.
    fun assert_pyth_pro_config_present_if_enabled<I>(registry: &OracleRegistry, enabled_sources: u8) {
        if ((enabled_sources & SOURCE_PYTH_PRO) == SOURCE_PYTH_PRO) {
            let key = PythProKey<I> {};
            assert!(bag::contains<PythProKey<I>>(&registry.configs, key), E_PYTH_PRO_CONFIG_REQUIRED);
        };
    }

    public fun add_symbol_price_config<I>(
        _admin_cap: &AdminCap,
        registry: &mut OracleRegistry,
        pyth_feeder_id: Option<ID>,
        stork_feeder_id: Option<vector<u8>>,
        enabled_sources: u8,
        max_slippage: u64,
    ) {
        check_version(registry);
        validate_config(&pyth_feeder_id, &stork_feeder_id, enabled_sources, max_slippage);
        assert_pyth_pro_config_present_if_enabled<I>(registry, enabled_sources);

        let key = TypeKey<I> {};
        assert!(!bag::contains<TypeKey<I>>(&registry.configs, key), E_CONFIG_ALREADY_EXISTS);
        let config = SymbolPriceConfig<I> {
            pyth_feeder_id,
            stork_feeder_id,
            enabled_sources,
            max_slippage,
        };
        bag::add<TypeKey<I>, SymbolPriceConfig<I>>(&mut registry.configs, key, config);

        sui::event::emit(ConfigAdded<I> { enabled_sources, max_slippage });
    }

    public fun remove_symbol_price_config<I>(
        _admin_cap: &AdminCap,
        registry: &mut OracleRegistry,
    ) {
        check_version(registry);
        let key = TypeKey<I> {};
        assert!(bag::contains<TypeKey<I>>(&registry.configs, key), E_CONFIG_NOT_FOUND);
        let SymbolPriceConfig<I> {
            pyth_feeder_id: _,
            stork_feeder_id: _,
            enabled_sources: _,
            max_slippage: _
        } = bag::remove(&mut registry.configs, key);

        sui::event::emit(ConfigRemoved<I> {});
    }

    public fun update_symbol_price_config<I>(
        _admin_cap: &AdminCap,
        registry: &mut OracleRegistry,
        pyth_feeder_id: Option<ID>,
        stork_feeder_id: Option<vector<u8>>,
        enabled_sources: u8,
        max_slippage: u64,
    ) {
        check_version(registry);
        validate_config(&pyth_feeder_id, &stork_feeder_id, enabled_sources, max_slippage);
        assert_pyth_pro_config_present_if_enabled<I>(registry, enabled_sources);

        let key = TypeKey<I> {};
        assert!(bag::contains<TypeKey<I>>(&registry.configs, key), E_CONFIG_NOT_FOUND);
        let config = bag::borrow_mut<TypeKey<I>, SymbolPriceConfig<I>>(&mut registry.configs, key);
        config.pyth_feeder_id = pyth_feeder_id;
        config.stork_feeder_id = stork_feeder_id;
        config.enabled_sources = enabled_sources;
        config.max_slippage = max_slippage;

        sui::event::emit(ConfigUpdated<I> { enabled_sources, max_slippage });
    }

    // ============ Pyth Pro (Lazer) Config Admin ============

    public fun add_pyth_pro_config<I>(
        _admin_cap: &AdminCap,
        registry: &mut OracleRegistry,
        feed_id: u32,
    ) {
        check_version(registry);
        let key = PythProKey<I> {};
        assert!(!bag::contains<PythProKey<I>>(&registry.configs, key), E_PYTH_PRO_CONFIG_ALREADY_EXISTS);
        bag::add<PythProKey<I>, PythProConfig<I>>(
            &mut registry.configs,
            key,
            PythProConfig<I> { feed_id },
        );
        sui::event::emit(PythProConfigAdded<I> { feed_id });
    }

    public fun remove_pyth_pro_config<I>(
        _admin_cap: &AdminCap,
        registry: &mut OracleRegistry,
    ) {
        check_version(registry);
        let key = PythProKey<I> {};
        assert!(bag::contains<PythProKey<I>>(&registry.configs, key), E_PYTH_PRO_CONFIG_NOT_FOUND);
        let PythProConfig<I> { feed_id: _ } = bag::remove(&mut registry.configs, key);
        sui::event::emit(PythProConfigRemoved<I> {});
    }

    public fun update_pyth_pro_config<I>(
        _admin_cap: &AdminCap,
        registry: &mut OracleRegistry,
        feed_id: u32,
    ) {
        check_version(registry);
        let key = PythProKey<I> {};
        assert!(bag::contains<PythProKey<I>>(&registry.configs, key), E_PYTH_PRO_CONFIG_NOT_FOUND);
        let config = bag::borrow_mut<PythProKey<I>, PythProConfig<I>>(&mut registry.configs, key);
        config.feed_id = feed_id;
        sui::event::emit(PythProConfigUpdated<I> { feed_id });
    }

    // ============ Pyth Pro Config Lookup ============

    public fun get_pyth_pro_config<I>(registry: &OracleRegistry): &PythProConfig<I> {
        check_version(registry);
        let key = PythProKey<I> {};
        assert!(bag::contains<PythProKey<I>>(&registry.configs, key), E_PYTH_PRO_CONFIG_NOT_FOUND);
        bag::borrow<PythProKey<I>, PythProConfig<I>>(&registry.configs, key)
    }

    public fun has_pyth_pro_config<I>(registry: &OracleRegistry): bool {
        check_version(registry);
        let key = PythProKey<I> {};
        bag::contains<PythProKey<I>>(&registry.configs, key)
    }

    public fun pyth_pro_config_feed_id<I>(c: &PythProConfig<I>): u32 { c.feed_id }

    // ============ Config Lookup ============

    public fun get_config<I>(registry: &OracleRegistry): &SymbolPriceConfig<I> {
        check_version(registry);
        let key = TypeKey<I> {};
        assert!(bag::contains<TypeKey<I>>(&registry.configs, key), E_CONFIG_NOT_FOUND);
        bag::borrow<TypeKey<I>, SymbolPriceConfig<I>>(&registry.configs, key)
    }

    public fun has_config<I>(registry: &OracleRegistry): bool {
        check_version(registry);
        let key = TypeKey<I> {};
        bag::contains<TypeKey<I>>(&registry.configs, key)
    }

    // ============ Config Getters ============

    public fun config_pyth_feeder_id<I>(c: &SymbolPriceConfig<I>): Option<ID> { c.pyth_feeder_id }
    public fun config_stork_feeder_id<I>(c: &SymbolPriceConfig<I>): Option<vector<u8>> { c.stork_feeder_id }
    public fun config_enabled_sources<I>(c: &SymbolPriceConfig<I>): u8 { c.enabled_sources }
    public fun config_max_slippage<I>(c: &SymbolPriceConfig<I>): u64 { c.max_slippage }

    public fun is_pyth_enabled<I>(c: &SymbolPriceConfig<I>): bool {
        (c.enabled_sources & SOURCE_PYTH) == SOURCE_PYTH
    }

    public fun is_stork_enabled<I>(c: &SymbolPriceConfig<I>): bool {
        (c.enabled_sources & SOURCE_STORK) == SOURCE_STORK
    }

    public fun is_pyth_pro_enabled<I>(c: &SymbolPriceConfig<I>): bool {
        (c.enabled_sources & SOURCE_PYTH_PRO) == SOURCE_PYTH_PRO
    }

    // ============ Price Construction ============

    public fun make_price(price: u128, expo: I64, conf: u64, publish_time: u64, source: u8): NormalizedPrice {
        NormalizedPrice { price, expo, conf, publish_time, source }
    }

    public fun make_pyth_price(price: u128, expo: I64, conf: u64, publish_time: u64): NormalizedPrice {
        make_price(price, expo, conf, publish_time, SOURCE_PYTH)
    }

    public fun make_stork_price(price: u128, expo: I64, conf: u64, publish_time: u64): NormalizedPrice {
        make_price(price, expo, conf, publish_time, SOURCE_STORK)
    }

    public fun make_pyth_pro_price(price: u128, expo: I64, conf: u64, publish_time: u64): NormalizedPrice {
        make_price(price, expo, conf, publish_time, SOURCE_PYTH_PRO)
    }

    // ============ NormalizedPrice Getters ============

    public fun price(p: &NormalizedPrice): u128 { p.price }
    public fun expo(p: &NormalizedPrice): I64 { p.expo }
    public fun conf(p: &NormalizedPrice): u64 { p.conf }
    public fun publish_time(p: &NormalizedPrice): u64 { p.publish_time }
    public fun source(p: &NormalizedPrice): u8 { p.source }

    // ============ Constants Getters ============

    public fun source_pyth(): u8 { SOURCE_PYTH }
    public fun source_stork(): u8 { SOURCE_STORK }
    public fun source_pyth_pro(): u8 { SOURCE_PYTH_PRO }
    public fun price_deviation_scale(): u128 { PRICE_DEVIATION_SCALE }
    public fun package_version(): u64 { PACKAGE_VERSION }
    public fun registry_version(registry: &OracleRegistry): u64 { registry.version }
}
