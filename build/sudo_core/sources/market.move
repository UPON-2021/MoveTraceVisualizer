
module sudo_core::market {
    use std::option::{Self, Option};
    use std::type_name::{Self, TypeName};
    use sui::math::min;

    use sui::event;
    use sui::transfer;
    use sui::bag::{Self, Bag};
    use sui::table::{Self, Table};
    use sui::clock::{Self, Clock};
    use sui::vec_set::{Self, VecSet};
    use sui::vec_map::{Self, VecMap};
    use sui::object::{Self, ID, UID};
    use sui::tx_context::{Self, TxContext};
    use sui::balance::{Self, Balance, Supply};
    use sui::coin::{Self, Coin, CoinMetadata};
    use sui::coin_registry::{Currency};
    use sui::sui::{SUI};
    use sui::dynamic_field::{Self as dynamic_field};
    use sui::dynamic_object_field::{Self};

    use pyth::price_info::{PriceInfoObject as PythFeeder};
    use pyth_v1::price_info::{PriceInfoObject as PythFeederV1};
    use pyth_lazer::update_v2::Update as PythProUpdateV2;

    use stork::state::StorkState;
    use zo_oracle::core::OracleRegistry;
    use sudo_core::oracle_adapter::{Self as oracle_adapter};

    use sudo_core::admin::AdminCap;
    use sudo_core::rate::{Self, Rate};
    use sudo_core::referral::{Self, Referral};
    use sudo_core::decimal::{Self, Decimal};
    use sudo_core::sdecimal::{Self, SDecimal};
    use sudo_core::agg_price::{Self, AggPrice};
    use sudo_core::position::{Self, Position, PositionConfig, PositionInstantExitFeeConfig};
    use sudo_core::model::{
        Self, RebaseFeeModel, ReservingFeeModel, FundingFeeModel,
    };
    use sudo_core::orders::{
        Self, OpenPositionOrder, DecreasePositionOrder,
        OpenPositionOrderV1_1, DecreasePositionOrderV1_1,
        OpenPositionOrderV2, DecreasePositionOrderV2,
        OpenMarketOrder, DecreaseMarketOrder,
    };
    use sudo_core::pool::{Self, Vault, Symbol, LossProtectionVault, VaultAmountConfig};
    use sudo_core::fee::{Self, FeeConfig, LiquidationFeeConfig};
    use sudo_core::price_impact::{Self, PriceImpactConfig};
    use sudo_core::srate;
    use sudo_core::funding::{
        Self,
        FundingState,
    };

    use sudo_nft::card::{Self, SudoCard};

    friend sudo_core::slp;

    // === Objects ===

    /// `Market` is the core storage of the protocol.
    struct Market<phantom L> has key {
        id: UID,

        // bit mask of versioned functions
        fun_mask: u256,

        vaults_locked: bool,
        symbols_locked: bool,

        rebate_rate: Rate,
        rebase_fee_model: ID,

        referrals: Table<address, Referral>,
        vaults: Bag,
        symbols: Bag,
        positions: Bag,
        orders: Bag,

        lp_supply: Supply<L>,
    }

    struct SymbolConfig has key, store {
        id: UID,
        max_opening_size: Decimal,
        max_opening_size_enabled: bool,
        max_opening_size_per_position: Decimal,
        max_opening_size_per_position_enabled: bool,
        instant_exit_fee_config: PositionInstantExitFeeConfig,
    }

    /// `WrappedPositionConfig` is a wrapper for position config.
    /// Currently, all users share a public object of position config. But we
    /// might support a customized position config for each user in future.
    struct WrappedPositionConfig<phantom I, phantom D> has key {
        id: UID,

        /// `enabled` is a a reserved field, to be used when upgrading
        /// in case of emergency.
        enabled: bool,
        inner: PositionConfig,
    }

    /// `PositionCap` is designed to to facilitate the dapp
    /// to retrieve the positions owned by the user.
    struct PositionCap<phantom C, phantom I, phantom D> has key {
        id: UID,
    }

    /// `OrderCap` is designed to to facilitate the dapp
    /// to retrieve the delegate orders created by the user.
    struct OrderCap<phantom C, phantom I, phantom D, phantom F> has key {
        id: UID,

        position_id: Option<ID>,
    }

    struct MarketVersion has key, store {
        id: UID,
        version: u64,
    }

    struct OrderConfig has key, store {
        id: UID,
        min_fee: u64,
        min_collateral_value: u64,
    }

    /// Config for max allowed timestamp difference between source and dest prices in swaps.
    /// When set, swap will abort if |source_price_timestamp - dest_price_timestamp| > max_interval.
    struct SwapPriceTimestampConfig has copy, drop, store {
        max_interval: u64,
    }

    struct LossProtectionVaultConfig<phantom C> has key, store {
        id: UID,
        enabled: bool,
        vault: LossProtectionVault<C>,
        liquidation_percentage: Rate,
        loss_percentage: Rate,
    }

    // === Tag structs ===

    /// `LONG` is a tag struct to indicate the direction of a position is long.
    struct LONG has drop {}
    /// `SHORT` is a tag struct to indicate the direction of a position is short.
    struct SHORT has drop {}
    /// `VaultName` is a tag struct to indicate the vault with collateral coin type.
    struct VaultName<phantom C> has copy, drop, store {}
    /// Key for dynamic field storing VaultAmountConfig per vault type.
    struct VaultAmountConfigKey<phantom C> has copy, drop, store {}
    /// Key for dynamic field storing the EOA authorized for pause delegate entrypoints.
    struct PauseAuthorityKey has copy, drop, store {}
    /// Key for dynamic field storing max allowed timestamp difference between source and dest prices in swaps.
    struct SwapPriceTimestampConfigKey has copy, drop, store {}

    struct SwapImpactConfigKey has copy, drop, store {}

    struct SwapImpactConfig has key, store {
        id: UID,
        enabled: bool,
        /// Fee per unit of TVL utilization: fee_rate = multiplier × (swap_value / total_vaults_value)
        impact_multiplier: Decimal,
        /// Hard cap on the total impact fee rate
        max_impact_rate: Rate,
    }

    struct EmaVolatilityFeeConfigKey has copy, drop, store {}

    struct EmaVolatilityFeeConfig has key, store {
        id: UID,
        enabled: bool,
        /// Scales EMA divergence into a fee rate: fee_rate = multiplier × max(source_div, dest_div)
        multiplier: Decimal,
        /// Hard cap on the volatility fee rate
        max_fee_rate: Rate,
    }
    /// `LossProtectionVaultName` is a tag struct to indicate the loss protection vault with collateral coin type.
    struct LossProtectionVaultName<phantom C> has copy, drop, store {}
    /// `SymbolName` is a tag struct to indicate the symbol with index coin type and direction.
    struct SymbolName<phantom I, phantom D> has copy, drop, store {}
    /// `PositionName` is a tag struct to indicate the position with collateral coin type,
    /// index coin type, direction, position cap id and owner.
    struct PositionName<phantom C, phantom I, phantom D> has copy, drop, store {
        id: ID,
        owner: address,
    }
    /// `OrderName` is a tag struct to indicate the open position order with collateral coin type,
    /// index coin type, direction, fee coin type, order id, owner and position id.
    struct OrderName<
        phantom C,
        phantom I,
        phantom D,
        phantom F,
    > has copy, drop, store {
        id: ID,
        owner: address,
        position_id: Option<ID>,
    }

    // === Events ===

    struct MarketCreated has copy, drop {
        referrals_parent: ID,
        vaults_parent: ID,
        symbols_parent: ID,
        positions_parent: ID,
        orders_parent: ID,
    }

    struct MarketFunMaskUpdated has copy, drop {
        fun_mask: u256,
    }

    struct VaultCreated<phantom C> has copy, drop {}

    struct LossProtectionVaultCreated<phantom C> has copy, drop {
        liquidation_percentage: Rate,
        loss_percentage: Rate,
    }

    struct LossProtectionVaultConfigUpdated<phantom C> has copy, drop {
        liquidation_percentage: Rate,
        loss_percentage: Rate,
    }

    struct LossProtectionVaultEnabledUpdated<phantom C> has copy, drop {
        enabled: bool,
    }

    struct SymbolCreated<phantom I, phantom D> has copy, drop {}

    struct SymbolRemoved<phantom I, phantom D> has copy, drop {}

    struct VaultRemoved<phantom C> has copy, drop {}

    struct VaultEmptied<phantom C> has copy, drop { withdrawn_amount: u64}

    struct CollateralAdded<phantom C, phantom I, phantom D> has copy, drop {}

    struct CollateralRemoved<phantom C, phantom I, phantom D> has copy, drop {}

    struct SymbolStatusUpdated<phantom I, phantom D> has copy, drop {
        open_enabled: bool,
        decrease_enabled: bool,
        liquidate_enabled: bool,
    }

    struct VaultStatusUpdated<phantom C> has copy, drop {
        enabled: bool,
    }

    struct VaultWeightUpdated<phantom C> has copy, drop {
        weight: u256,
    }

    struct VaultAmountConfigUpdated<phantom C> has copy, drop {
        min_amount: u64,
        max_amount: u64,
    }

    struct SwapPriceTimestampConfigUpdated has copy, drop {
        max_interval: u64,
    }

    struct FeeConfigUpdated<phantom L> has copy, drop {
        fee_rate_percent: u8,
        fee_collector: address,
    }

    struct LiquidationFeeConfigUpdated<phantom L> has copy, drop {
        fee_rate: Rate,
        fee_collector: address,
    }

    struct MarketVersionUpdated<phantom L> has copy, drop {
        old_version: u64,
        new_version: u64,
    }

    struct OrderConfigUpdated<phantom L> has copy, drop {
        min_fee: u64,
        min_collateral_value: u64,
    }

    struct PositionConfigReplaced<phantom I, phantom D> has copy, drop {
        max_leverage: u64,
        min_holding_duration: u64,
        max_reserved_multiplier: u64,
        min_collateral_value: u256,
        open_fee_bps: u128,
        decrease_fee_bps: u128,
        liquidation_threshold: u128,
        liquidation_bonus: u128,
    }

    struct PositionClaimed<N: copy + drop, E: copy + drop> has copy, drop {
        position_name: Option<N>,
        event: E,
    }

    struct Deposited<phantom C> has copy, drop {
        minter: address,
        price: Decimal,
        deposit_amount: u64,
        mint_amount: u64,
        fee_value: Decimal,
    }

    struct AdminLiquidityAdded<phantom C> has copy, drop {
        depositer: address,
        deposit_amount: u64,
        after_liquidity: u64,
    }

    struct LossProtectionVaultDeposited<phantom C> has copy, drop {
        depositer: address,
        deposit_amount: u64,
        after_balance: u64,
    }

    struct LossProtectionVaultWithdrawn<phantom C> has copy, drop {
        withdrawer: address,
        withdraw_amount: u64,
        after_balance: u64,
    }

    struct Withdrawn<phantom C> has copy, drop {
        burner: address,
        price: Decimal,
        withdraw_amount: u64,
        burn_amount: u64,
        fee_value: Decimal,
    }

    struct Swapped<phantom S, phantom D> has copy, drop {
        swapper: address,
        source_price: Decimal,
        dest_price: Decimal,
        source_amount: u64,
        dest_amount: u64,
        fee_value: Decimal,
    }

    struct OrderCreated<N: copy + drop, E: copy + drop> has copy, drop {
        order_name: N,
        event: E,
    }

    struct OrderExecuted<N: copy + drop, PC: copy + drop> has copy, drop {
        executor: address,
        order_name: N,
        claim: PC,
    }

    struct OrderCleared<N: copy + drop> has copy, drop {
        order_name: N,
    }

    struct VaultInfo has drop {
        price: AggPrice,
        value: Decimal,
    }

    // === Hot Potato ===

    struct VaultsValuation {
        timestamp: u64,
        num: u64,
        handled: VecMap<TypeName, VaultInfo>,
        total_weight: Decimal,
        value: Decimal,
    }

    struct SymbolsValuation {
        timestamp: u64,
        num: u64,
        lp_supply_amount: Decimal,
        handled: VecSet<TypeName>,
        value: SDecimal,
    }


    // === Trading Feeder Config ===
    struct TradingFeederKey has copy, drop, store {
        id: ID
    }
    struct TradingFeederPriceConfig has key, store {
        id: UID,
        max_interval: u64,
        max_confidence: u64,
        use_confidence_adjusted_price: bool,
        confidence_adjust_percentage: Decimal,
    }

    // === Pyth Pro Trading Config ===
    struct TradingPythProKeyV1<phantom I> has copy, drop, store {}

    struct TradingPythProConfigV1 has key, store {
        id: UID,
        max_interval: u64,
        max_confidence: u64,
        use_confidence_adjusted_price: bool,
        confidence_adjust_percentage: Decimal,
    }

    // === Errors ===
    // common errors
    const ERR_FUNCTION_VERSION_EXPIRED: u64 = 1;
    const ERR_MARKET_ALREADY_LOCKED: u64 = 2;
    // referral errors
    const ERR_ALREADY_HAS_REFERRAL: u64 = 3;
    // perpetual trading errors
    const ERR_INVALID_DIRECTION: u64 = 4;
    const ERR_CAN_NOT_CREATE_ORDER: u64 = 5;
    const ERR_CAN_NOT_TRADE_IMMEDIATELY: u64 = 6;
    // deposit, withdraw and swap errors
    const ERR_VAULT_ALREADY_HANDLED: u64 = 7;
    const ERR_SYMBOL_ALREADY_HANDLED: u64 = 8;
    const ERR_VAULTS_NOT_TOTALLY_HANDLED: u64 = 9;
    const ERR_SYMBOLS_NOT_TOTALLY_HANDLED: u64 = 10;
    const ERR_UNEXPECTED_MARKET_VALUE: u64 = 11;
    const ERR_MISMATCHED_RESERVING_FEE_MODEL: u64 = 12;
    const ERR_SWAPPING_SAME_COINS: u64 = 13;

    // additional errors
    const ERR_ORDER_COLLATERAL_VALUE_INSUFFICIENT: u64 = 14;
    const ERR_UNSUPPORTED_FEE_COIN: u64 = 15;
    const ERR_ORDER_FEE_INSUFFICIENT: u64 = 16;
    const ERR_INVALID_LIMIT_INDEX_PRICE: u64 = 17;

    // admin errors
    const ERR_VAULT_VAULE_TOO_LARGE_TO_EMPTY: u64 = 18;
    const ERR_VAULT_RESERVED_AMOUNT_NOT_ZERO: u64 = 19;

    // new errors
    const ERR_EXCEED_MAX_OPENING_SIZE: u64 = 20;
    const ERR_EXCEED_MAX_OPENING_SIZE_PER_POSITION: u64 = 21;
    const ERR_INVALID_FEE_RATE_PERCENT: u64 = 22;

    const ERR_INVALID_OPEN_AMOUNT: u64 = 23;
    const ERR_INVALID_COLLATERAL: u64 = 24;
    const ERR_INVALID_DECREASE_AMOUNT: u64 = 25;
    const ERR_INVALID_FEE: u64 = 26;
    const ERR_INVALID_FEE_COIN: u64 = 27;
    const ERR_MARKET_VERSION_EXCEEDS_CURRENT: u64 = 28;
    const ERR_MARKET_VERSION_MISMATCH: u64 = 29;
    const ERR_INVALID_DECIMAL_VALUE: u64 = 30;
    const ERR_LOSS_PROTECTION_VAULT_NOT_EXISTS: u64 = 31;
    const ERR_LOSS_PROTECTION_VAULT_ALREADY_EXISTS: u64 = 32;
    const ERR_INSUFFICIENT_VAULT_BALANCE: u64 = 33;
    const ERR_INVALID_LOSS_PROTECTION_PERCENTAGE: u64 = 34;
    const ERR_INVALID_DEPOSIT_AMOUNT: u64 = 35;
    const ERR_INVALID_WITHDRAW_AMOUNT: u64 = 36;
    const ERR_SWAP_PRICE_TIMESTAMP_DIFF_EXCEEDED: u64 = 37;
    const ERR_INVALID_SWAP_IMPACT_MULTIPLIER: u64 = 38;
    const ERR_SWAP_IMPACT_RATE_EXCEEDS_CAP: u64 = 39;
    const ERR_INVALID_EMA_VOLATILITY_MULTIPLIER: u64 = 40;
    const ERR_EMA_VOLATILITY_RATE_EXCEEDS_CAP: u64 = 41;
    const ERR_NO_PAUSE_AUTHORITY: u64 = 42;
    const ERR_NOT_PAUSE_AUTHORITY: u64 = 43;

    // order constants
    const ORDER_MIN_COLLATERAL_VALUE: u64 = 10; // 10 USD
    const ORDER_MIN_FEE: u64 = 10000000; // 0.01 USD
    const ORDER_MIN_FEE_MULTIPLIER: u64 = 1_000_000_000; // 1000000000

    // treasury constants
    const TREASURY_ADDRESS: address = @0x9399c7f4aae1db1dfdea97d93f738e2fbef1f51e8ca015a456056ea951091bdc;

    // sudo card constants
    const BLACK_CARD_TIER: u8 = 0;
    const EMERALD_CARD_TIER: u8 = 1;
    const SILVER_CARD_TIER: u8 = 2;
    const BLACK_CARD_MAX_REBATE: u64 = 50;
    const EMERALD_CARD_MAX_REBATE: u64 = 45;
    const SILVER_CARD_MAX_REBATE: u64 = 35;
    const BLACK_CARD_START_REBATE: u64 = 20;
    const EMERALD_CARD_START_REBATE: u64 = 15;
    const SILVER_CARD_START_REBATE: u64 = 12;

    // admin constants
    const MAX_ADMIN_WITHDRAWABLE_USD_VALUE: u64 = 1;

    // config fee rate percent
    const WAD: u256 = 1_000_000_000_000_000_000;

    const MAX_CONFIG_FEE_RATE_PERCENT: u256 = 50 * WAD / 100; // 50%
    const MIN_CONFIG_FEE_RATE_PERCENT: u256 = WAD / 100; // 1%

    // === dynamic object keys ===
    const FEE_CONFIG_DYNAMIC_KEY: u64 = 10001;
    const MARKET_VERSION_DYNAMIC_KEY: u64 = 10002;
    const ORDER_CONFIG_DYNAMIC_KEY: u64 = 10003;
    const LIQUIDATION_FEE_CONFIG_DYNAMIC_KEY: u64 = 10004;

    // === versioning ===
    const CURRENT_PACKAGE_VERSION: u64 = 41;

    // === function masks ===
    const FUNC_MASK_ADD_NEW_REFERRAL: u256 = 0x1;
    const FUNC_MASK_OPEN_POSITION: u256 = 0x2; // 0x1 << 1
    const FUNC_MASK_DECREASE_POSITION: u256 = 0x4; // 0x1 << 2
    const FUNC_MASK_DECREASE_RESERVED_FROM_POSITION: u256 = 0x8; // 0x1 << 3
    const FUNC_MASK_PLEDGE_IN_POSITION: u256 = 0x10; // 0x1 << 4
    const FUNC_MASK_REDEEM_FROM_POSITION: u256 = 0x20; // 0x1 << 5
    const FUNC_MASK_LIQUIDATE_POSITION: u256 = 0x40; // 0x1 << 6
    const FUNC_MASK_CLEAR_CLOSED_POSITION: u256 = 0x80; // 0x1 << 7
    const FUNC_MASK_EXECUTE_OPEN_POSITION_ORDER: u256 = 0x100; // 0x1 << 8
    const FUNC_MASK_EXECUTE_DECREASE_POSITION_ORDER: u256 = 0x200; // 0x1 << 9
    const FUNC_MASK_CLEAR_OPEN_POSITION_ORDER: u256 = 0x400; // 0x1 << 10
    const FUNC_MASK_CLEAR_DECREASE_POSITION_ORDER: u256 = 0x800; // 0x1 << 11
    const FUNC_MASK_DEPOSIT: u256 = 0x1000; // 0x1 << 12
    const FUNC_MASK_WITHDRAW: u256 = 0x2000; // 0x1 << 13
    const FUNC_MASK_SWAP: u256 = 0x4000; // 0x1 << 14
    const FUNC_MASK_CREATE_VAULTS_VALUATION: u256 = 0x8000; // 0x1 << 15
    const FUNC_MASK_CREATE_SYMBOLS_VALUATION: u256 = 0x10000; // 0x1 << 16
    const FUNC_MASK_VALUATE_VAULT: u256 = 0x20000; // 0x1 << 17
    const FUNC_MASK_VALUATE_SYMBOL: u256 = 0x40000; // 0x1 << 18
    const FUNC_MASK_OPEN_POSITION_V1_1: u256 = 0x80000; // 0x1 << 19
    const FUNC_MASK_DECREASE_POSITION_V1_1: u256 = 0x100000; // 0x1 << 20
    const FUNC_MASK_REDEEM_POSITION_V1_1: u256 = 0x200000; // 0x1 << 21
    const FUNC_MASK_LIQUIDATE_POSITION_V1_1: u256 = 0x400000; // 0x1 << 22
    const FUNC_MASK_EXECUTE_OPEN_POSITION_ORDER_V1_1: u256 = 0x800000; // 0x1 << 23
    const FUNC_MASK_EXECUTE_DECREASE_POSITION_ORDER_V1_1: u256 = 0x1000000; // 0x1 << 24
    const FUNC_MASK_CLEAR_OPEN_POSITION_ORDER_V1_1: u256 = 0x2000000; // 0x1 << 25
    const FUNC_MASK_CLEAR_DECREASE_POSITION_ORDER_V1_1: u256 = 0x4000000; // 0x1 << 26
    const FUNC_MASK_VALUATE_VAULT_V1_1: u256 = 0x8000000; // 0x1 << 27
    const FUNC_MASK_VALUATE_SYMBOL_V1_1: u256 = 0x10000000; // 0x1 << 28
    const FUNC_MASK_OPEN_POSITION_V1_2: u256 = 0x20000000; // 0x1 << 29
    const FUNC_MASK_DECREASE_POSITION_V1_2: u256 = 0x40000000; // 0x1 << 30
    const FUNC_MASK_OPEN_POSITION_V1_3: u256 = 0x80000000; // 0x1 << 31
    const FUNC_MASK_DECREASE_POSITION_V1_3: u256 = 0x100000000; // 0x1 << 32
    const FUNC_MASK_ADMIN_DECREASE_POSITION_V1_2: u256 = 0x200000000; // 0x1 << 33
    const FUNC_MASK_ADMIN_CLEAR_CLOSED_POSITION: u256 = 0x400000000; // 0x1 << 34
    const FUNC_MASK_ADMIN_DECREASE_POSITION_V1_3: u256 = 0x800000000; // 0x1 << 35
    const FUNC_MASK_ADMIN_CLEAR_CLOSED_POSITION_V1_1: u256 = 0x1000000000; // 0x1 << 36
    const FUNC_MASK_ADMIN_REMOVE_SYMBOL_FROM_BAG: u256 = 0x2000000000; // 0x1 << 37
    const FUNC_MASK_ADMIN_REMOVE_VAULT_FROM_BAG: u256 = 0x4000000000; // 0x1 << 38
    const FUNC_MASK_ADMIN_EMPTY_VAULT: u256 = 0x8000000000; // 0x1 << 39
    const FUNC_MASK_ADMIN_ADD_LIQUIDITY_TO_VAULT: u256 = 0x10000000000; // 0x1 << 40
    const FUNC_MASK_EXECUTE_OPEN_POSITION_ORDER_V1_2: u256 = 0x20000000000; // 0x1 << 41
    const FUNC_MASK_EXECUTE_DECREASE_POSITION_ORDER_V1_2: u256 = 0x40000000000; // 0x1 << 42
    const FUNC_MASK_OPEN_POSITION_COMMON: u256 = 0x80000000000; // 0x1 << 43
    const FUNC_MASK_OPEN_POSITION_V2: u256 = 0x100000000000; // 0x1 << 44
    const FUNC_MASK_OPEN_POSITION_WITH_SCARD: u256 = 0x200000000000; // 0x1 << 45
    const FUNC_MASK_DECREASE_POSITION_COMMON: u256 = 0x400000000000; // 0x1 << 46
    const FUNC_MASK_DECREASE_POSITION_V2: u256 = 0x800000000000; // 0x1 << 47
    const FUNC_MASK_DECREASE_POSITION_WITH_SCARD: u256 = 0x1000000000000; // 0x1 << 48
    const FUNC_MASK_DEPOSIT_PTB: u256 = 0x2000000000000; // 0x1 << 49
    const FUNC_MASK_WITHDRAW_PTB: u256 = 0x4000000000000; // 0x1 << 50
    const FUNC_MASK_CLEAR_OPEN_POSITION_ORDER_V2: u256 = 0x8000000000000; // 0x1 << 51
    const FUNC_MASK_CLEAR_DECREASE_POSITION_ORDER_V2: u256 = 0x10000000000000; // 0x1 << 52
    const FUNC_MASK_EXECUTE_OPEN_POSITION_ORDER_V2: u256 = 0x20000000000000; // 0x1 << 53
    const FUNC_MASK_EXECUTE_DECREASE_POSITION_ORDER_V2: u256 = 0x40000000000000; // 0x1 << 54
    const FUNC_MASK_CLEAR_OPEN_POSITION_ORDER_UNIFIED: u256 = 0x80000000000000; // 0x1 << 55
    const FUNC_MASK_CLEAR_DECREASE_POSITION_ORDER_UNIFIED: u256 = 0x100000000000000; // 0x1 << 56
    const FUNC_MASK_OPEN_POSITION_V2_1: u256 = 0x200000000000000; // 0x1 << 57
    const FUNC_MASK_OPEN_POSITION_WITH_SCARD_V1: u256 = 0x400000000000000; // 0x1 << 58
    const FUNC_MASK_DECREASE_POSITION_V2_1: u256 = 0x800000000000000; // 0x1 << 59
    const FUNC_MASK_DECREASE_POSITION_WITH_SCARD_V1: u256 = 0x1000000000000000; // 0x1 << 60
    const FUNC_MASK_EXECUTE_OPEN_POSITION_ORDER_V2_1: u256 = 0x2000000000000000; // 0x1 << 61
    const FUNC_MASK_EXECUTE_DECREASE_POSITION_ORDER_V2_1: u256 = 0x4000000000000000; // 0x1 << 62
    const FUNC_MASK_OPEN_POSITION_V3: u256 = 0x8000000000000000; // 0x1 << 63
    const FUNC_MASK_OPEN_POSITION_WITH_SCARD_V2: u256 = 0x10000000000000000; // 0x1 << 64
    const FUNC_MASK_DECREASE_POSITION_WITH_SCARD_V2: u256 = 0x20000000000000000; // 0x1 << 65
    const FUNC_MASK_EXECUTE_OPEN_MARKET_ORDER: u256 = 0x40000000000000000; // 0x1 << 66
    const FUNC_MASK_EXECUTE_DECREASE_MARKET_ORDER: u256 = 0x80000000000000000; // 0x1 << 67
    const FUNC_MASK_CLEAR_OPEN_MARKET_ORDER: u256 = 0x100000000000000000; // 0x1 << 68
    const FUNC_MASK_CLEAR_DECREASE_MARKET_ORDER: u256 = 0x200000000000000000; // 0x1 << 69
    const FUNC_MASK_OPEN_POSITION_COMMON_V2: u256 = 0x400000000000000000; // 0x1 << 70
    const FUNC_MASK_DECREASE_POSITION_COMMON_V2: u256 = 0x800000000000000000; // 0x1 << 71
    const FUNC_MASK_DECREASE_POSITION_V3: u256 = 0x1000000000000000000; // 0x1 << 72
    const FUNC_MASK_ADMIN_DEPOSIT_TO_LOSS_PROTECTION_VAULT: u256 = 0x2000000000000000000; // 0x1 << 73
    const FUNC_MASK_ADMIN_WITHDRAW_FROM_LOSS_PROTECTION_VAULT: u256 = 0x4000000000000000000; // 0x1 << 74
    const FUNC_MASK_ADMIN_UPDATE_LOSS_PROTECTION_VAULT_CONFIG: u256 = 0x8000000000000000000; // 0x1 << 75
    const FUNC_MASK_ADMIN_SET_LOSS_PROTECTION_VAULT_ENABLED: u256 = 0x10000000000000000000; // 0x1 << 76
    const FUNC_MASK_SWAP_V2: u256 = 0x20000000000000000000; // 0x1 << 77
    const FUNC_MASK_EXECUTE_OPEN_POSITION_ORDER_V3: u256 = 0x40000000000000000000; // 0x1 << 78
    const FUNC_MASK_EXECUTE_OPEN_MARKET_ORDER_V2: u256 = 0x80000000000000000000; // 0x1 << 79
    const FUNC_MASK_EXECUTE_DECREASE_MARKET_ORDER_V2: u256 = 0x100000000000000000000; // 0x1 << 80
    const FUNC_MASK_EXECUTE_DECREASE_POSITION_ORDER_V3: u256 = 0x200000000000000000000; // 0x1 << 81
    const FUNC_MASK_VALUATE_SYMBOL_V2: u256 = 0x400000000000000000000; // 0x1 << 82
    const FUNC_MASK_EXECUTE_OPEN_POSITION_ORDER_V3_1: u256 = 0x800000000000000000000; // 0x1 << 83
    const FUNC_MASK_EXECUTE_OPEN_MARKET_ORDER_V3_1: u256 = 0x1000000000000000000000; // 0x1 << 84
    const FUNC_MASK_EXECUTE_DECREASE_MARKET_ORDER_V3_1: u256 = 0x2000000000000000000000; // 0x1 << 85
    const FUNC_MASK_EXECUTE_DECREASE_POSITION_ORDER_V3_1: u256 = 0x4000000000000000000000; // 0x1 << 86
    const FUNC_MASK_LIQUIDATE_POSITION_V3_1: u256 = 0x8000000000000000000000; // 0x1 << 87

    // === Internal Functions ===

    #[lint_allow(self_transfer)]
    fun pay_from_balance<T>(
        balance: Balance<T>,
        receiver: address,
        ctx: &mut TxContext,
    ) {
        if (balance::value(&balance) > 0) {
            transfer::public_transfer(coin::from_balance(balance, ctx), receiver);
        } else {
            balance::destroy_zero(balance);
        }
    }

    fun get_referral_data(
        referrals: &Table<address, Referral>,
        owner: address
    ): (Rate, address) {
        if (table::contains(referrals, owner)) {
            let referral = table::borrow(referrals, owner);
            (referral::get_rebate_rate(referral), referral::get_referrer(referral))
        } else {
            (rate::zero(), @0x0)
        }
    }

    fun validate_config_fee_rate(fee_rate_percent: u256) {
        assert!(fee_rate_percent >= MIN_CONFIG_FEE_RATE_PERCENT && fee_rate_percent <= MAX_CONFIG_FEE_RATE_PERCENT, ERR_INVALID_FEE_RATE_PERCENT);
    }

    fun calculate_card_rebate_rate(card: &SudoCard): Rate {
        let max_rebate = max_rebate_for_tier(card::get_tier(card));
        let start_rebate = start_rebate_for_tier(card::get_tier(card));

        let level = (card::get_level(card) as u64);
        let cap_level: u64 = 25; // The level at which the fee rebate rate caps
        let level_squared = min(level * level, cap_level * cap_level);

        // Calculate the rebate rate (in decimals, assuming max_rebate is in percentage)
        // (start_rebate + (max_rebate - start_rebate) * level_squared / cap_level_squared) / 100
        let rebate_rate = decimal::div_by_u64(decimal::add(decimal::from_u64(start_rebate), decimal::div_by_u64(decimal::from_u64((max_rebate - start_rebate) * level_squared), (cap_level * cap_level))), 100);

        decimal::to_rate(rebate_rate)
    }

    fun max_rebate_for_tier(
        tier: u8,
    ): u64 {
        if (tier == BLACK_CARD_TIER) {
            BLACK_CARD_MAX_REBATE
        } else if (tier == EMERALD_CARD_TIER) {
            EMERALD_CARD_MAX_REBATE
        } else if (tier == SILVER_CARD_TIER) {
            SILVER_CARD_MAX_REBATE
        } else {
            (0 as u64)
        }
    }

    fun start_rebate_for_tier(
        tier: u8,
    ): u64 {
        if (tier == BLACK_CARD_TIER) {
            BLACK_CARD_START_REBATE
        } else if (tier == EMERALD_CARD_TIER) {
            EMERALD_CARD_START_REBATE
        } else if (tier == SILVER_CARD_TIER) {
            SILVER_CARD_START_REBATE
        } else {
            (0 as u64)
        }
    }

    fun finalize_vaults_valuation<L>(
        market: &mut Market<L>,
        valuation: VaultsValuation,
    ): (VecMap<TypeName, VaultInfo>, Decimal, Decimal) {
        let VaultsValuation {
            timestamp: _,
            num,
            handled,
            total_weight,
            value,
        } = valuation;
        assert!(vec_map::size(&handled) == num, ERR_VAULTS_NOT_TOTALLY_HANDLED);
        // release vaults
        market.vaults_locked = false;

        (handled, total_weight, value)
    }

    fun finalize_symbols_valuation<L>(
        market: &mut Market<L>,
        valuation: SymbolsValuation,
    ): SDecimal {
        let SymbolsValuation {
            timestamp: _,
            num,
            lp_supply_amount: _,
            handled,
            value,
        } = valuation;
        assert!(vec_set::size(&handled) == num, ERR_SYMBOLS_NOT_TOTALLY_HANDLED);
        // release symbols
        market.symbols_locked = false;

        value
    }

    fun finalize_market_valuation<L>(
        market: &mut Market<L>,
        vaults_valuation: VaultsValuation,
        symbols_valuation: SymbolsValuation,
    ): (
        VecMap<TypeName, VaultInfo>,
        Decimal,
        Decimal,
        Decimal,
    ) {
        let (handled_vaults, total_weight, total_vaults_value) =
            finalize_vaults_valuation(market, vaults_valuation);
        let total_symbols_value =
            finalize_symbols_valuation(market, symbols_valuation);

        let market_value = sdecimal::add_with_decimal(
            total_symbols_value,
            total_vaults_value,
        );
        // This should not happen, but we need to check it
        assert!(sdecimal::is_positive(&market_value), ERR_UNEXPECTED_MARKET_VALUE);

        (
            handled_vaults,
            total_weight,
            total_vaults_value,
            sdecimal::value(&market_value),
        )
    }

    public(friend) fun create_market<L>(
        lp_supply: Supply<L>,
        rebate_rate: Rate,
        ctx: &mut TxContext,
    ) {
        // create rebase fee model
        let model_id = model::create_rebase_fee_model(
            rate::from_permyriad(1), // 0.01 %
            decimal::from_raw(10_000_000_000_000_000), // 0.01
            ctx,
        );

        let market = Market {
            id: object::new(ctx),
            fun_mask: 0x0,
            vaults_locked: false,
            symbols_locked: false,
            rebate_rate,
            rebase_fee_model: model_id,
            referrals: table::new(ctx),
            vaults: bag::new(ctx),
            symbols: bag::new(ctx),
            positions: bag::new(ctx),
            orders: bag::new(ctx),
            lp_supply,
        };
        // emit market created
        event::emit(MarketCreated {
            referrals_parent: object::id(&market.referrals),
            vaults_parent: object::id(&market.vaults),
            symbols_parent: object::id(&market.symbols),
            positions_parent: object::id(&market.positions),
            orders_parent: object::id(&market.orders),
        });

        transfer::share_object(market);
    }

    // === entry functions ===

    // deprecated
    public entry fun add_new_vault<L, C>(
        _a: &AdminCap,
        market: &mut Market<L>,
        weight: u256,
        max_interval: u64,
        max_price_confidence: u64,
        coin_metadata: &CoinMetadata<C>,
        feeder: &PythFeeder,
        param_multiplier: u256,
        ctx: &mut TxContext,
    ) {
        abort(0)
    }

    public entry fun initialize_loss_protection_vault<L, C>(
        _a: &AdminCap,
        market: &mut Market<L>,
        liquidation_percentage: u128,
        loss_percentage: u128,
        ctx: &mut TxContext,
    ) {
        // Check if loss protection vault already exists
        let vault_name = LossProtectionVaultName<C> {};
        assert!(
            !dynamic_object_field::exists_(&market.id, vault_name),
            ERR_LOSS_PROTECTION_VAULT_ALREADY_EXISTS,
        );

        // Validate percentages are between 0 and 1
        let liquidation_rate = rate::from_raw(liquidation_percentage);
        let loss_rate = rate::from_raw(loss_percentage);
        assert!(
            rate::ge(&liquidation_rate, &rate::zero()) && rate::le(&liquidation_rate, &rate::one()),
            ERR_INVALID_LOSS_PROTECTION_PERCENTAGE,
        );
        assert!(
            rate::ge(&loss_rate, &rate::zero()) && rate::le(&loss_rate, &rate::one()),
            ERR_INVALID_LOSS_PROTECTION_PERCENTAGE,
        );

        let loss_protection_vault = pool::new_loss_protection_vault<C>();
        
        // Store loss protection vault config using dynamic_object_field
        dynamic_object_field::add(
            &mut market.id,
            vault_name,
            LossProtectionVaultConfig<C> {
                id: object::new(ctx),
                enabled: false,
                vault: loss_protection_vault,
                liquidation_percentage: liquidation_rate,
                loss_percentage: loss_rate,
            },
        );

        // emit loss protection vault created
        event::emit(LossProtectionVaultCreated<C> {
            liquidation_percentage: liquidation_rate,
            loss_percentage: loss_rate,
        });
    }

    public entry fun replace_vault_feeder<L, C>(
        _a: &AdminCap,
        market: &mut Market<L>,
        feeder: &PythFeederV1,
    ) {
        let vault: &mut Vault<C> = bag::borrow_mut(
            &mut market.vaults,
            VaultName<C> {},
        );

        agg_price::update_agg_price_config_feeder(
            pool::mut_vault_price_config(vault),
            feeder,
        );
    }

    // deprecated
    public entry fun add_new_symbol<L, I, D>(
        _a: &AdminCap,
        market: &mut Market<L>,
        max_interval: u64,
        max_price_confidence: u64,
        coin_metadata: &CoinMetadata<I>,
        feeder: &PythFeeder,
        param_multiplier: u256,
        param_max: u128,
        max_leverage: u64,
        min_holding_duration: u64,
        max_reserved_multiplier: u64,
        min_collateral_value: u256,
        open_fee_bps: u128,
        decrease_fee_bps: u128,
        liquidation_threshold: u128,
        liquidation_bonus: u128,
        ctx: &mut TxContext,
    ) {
        abort(0)
    }

    public entry fun replace_symbol_feeder<L, I, D>(
        _a: &AdminCap,
        market: &mut Market<L>,
        feeder: &PythFeederV1,
    ) {
        let symbol: &mut Symbol = bag::borrow_mut(
            &mut market.symbols,
            SymbolName<I, D> {},
        );

        agg_price::update_agg_price_config_feeder(
            pool::mut_symbol_price_config(symbol),
            feeder,
        );
    }

    public entry fun add_collateral_to_symbol<L, C, I, D>(
        _a: &AdminCap,
        market: &mut Market<L>,
        _ctx: &mut TxContext,
    ) {
        let symbol: &mut Symbol = bag::borrow_mut(
            &mut market.symbols,
            SymbolName<I, D> {},
        );
        pool::add_collateral_to_symbol<C>(symbol);

        // emit collateral added
        event::emit(CollateralAdded<C, I, D> {});
    }

    public entry fun remove_collateral_from_symbol<L, C, I, D>(
        _a: &AdminCap,
        market: &mut Market<L>,
        _ctx: &mut TxContext,
    ) {
        let symbol: &mut Symbol = bag::borrow_mut(
            &mut market.symbols,
            SymbolName<I, D> {},
        );
        pool::remove_collateral_from_symbol<C>(symbol);

        // emit collateral removed
        event::emit(CollateralRemoved<C, I, D> {});
    }

    fun assert_sender_is_pause_authority<L>(market: &Market<L>, ctx: &TxContext) {
        let key = PauseAuthorityKey {};
        assert!(dynamic_field::exists_(&market.id, key), ERR_NO_PAUSE_AUTHORITY);
        let authority = *dynamic_field::borrow(&market.id, key);
        assert!(tx_context::sender(ctx) == authority, ERR_NOT_PAUSE_AUTHORITY);
    }

    fun set_symbol_status_impl<L, I, D>(
        market: &mut Market<L>,
        open_enabled: bool,
        decrease_enabled: bool,
        liquidate_enabled: bool,
    ) {
        let symbol: &mut Symbol = bag::borrow_mut(
            &mut market.symbols,
            SymbolName<I, D> {},
        );
        pool::set_symbol_status(symbol, open_enabled, decrease_enabled, liquidate_enabled);

        event::emit(SymbolStatusUpdated<I, D> {
            open_enabled,
            decrease_enabled,
            liquidate_enabled,
        });
    }

    fun set_vault_status_impl<L, C>(
        market: &mut Market<L>,
        enabled: bool,
    ) {
        let vault: &mut Vault<C> = bag::borrow_mut(
            &mut market.vaults,
            VaultName<C> {},
        );
        pool::set_vault_status<C>(vault, enabled);

        event::emit(VaultStatusUpdated<C> {
            enabled
        });
    }

    public entry fun set_pause_authority<L>(
        _a: &AdminCap,
        market: &mut Market<L>,
        authority: Option<address>,
    ) {
        let key = PauseAuthorityKey {};
        if (option::is_some(&authority)) {
            let addr = *option::borrow(&authority);
            if (dynamic_field::exists_(&market.id, key)) {
                let existing = dynamic_field::borrow_mut(&mut market.id, key);
                *existing = addr;
            } else {
                dynamic_field::add(&mut market.id, key, addr);
            };
        } else {
            if (dynamic_field::exists_(&market.id, key)) {
                let _: address = dynamic_field::remove<PauseAuthorityKey, address>(&mut market.id, key);
            };
        };
    }

    // add in v1.1.1
    public entry fun set_symbol_status<L, I, D>(
        _a: &AdminCap,
        market: &mut Market<L>,
        open_enabled: bool,
        decrease_enabled: bool,
        liquidate_enabled: bool,
    ) {
        set_symbol_status_impl<L, I, D>(
            market,
            open_enabled,
            decrease_enabled,
            liquidate_enabled,
        );
    }

    public entry fun set_symbol_status_delegate<L, I, D>(
        market: &mut Market<L>,
        open_enabled: bool,
        decrease_enabled: bool,
        liquidate_enabled: bool,
        ctx: &TxContext,
    ) {
        assert_sender_is_pause_authority(market, ctx);
        set_symbol_status_impl<L, I, D>(
            market,
            open_enabled,
            decrease_enabled,
            liquidate_enabled,
        );
    }

    public entry fun set_vault_status<L, C>(
        _a: &AdminCap,
        market: &mut Market<L>,
        enabled: bool,
    ) {
        set_vault_status_impl<L, C>(market, enabled);
    }

    public entry fun set_vault_status_delegate<L, C>(
        market: &mut Market<L>,
        enabled: bool,
        ctx: &TxContext,
    ) {
        assert_sender_is_pause_authority(market, ctx);
        set_vault_status_impl<L, C>(market, enabled);
    }

    public entry fun set_vault_weight<L, C>(
        _a: &AdminCap,
        market: &mut Market<L>,
        weight: u256,
    ) {
        let vault: &mut Vault<C> = bag::borrow_mut(
            &mut market.vaults,
            VaultName<C> {},
        );
        pool::set_vault_weight<C>(vault, weight);

        // emit vault weight updated
        event::emit(VaultWeightUpdated<C> {
            weight
        });
    }

    public entry fun set_vault_amount_config<L, C>(
        _a: &AdminCap,
        market: &mut Market<L>,
        min_amount: u64,
        max_amount: u64,
    ) {
        let config = pool::new_vault_amount_config(min_amount, max_amount);
        let key = VaultAmountConfigKey<C> {};
        if (dynamic_field::exists_(&market.id, key)) {
            let existing = dynamic_field::borrow_mut(&mut market.id, key);
            *existing = config;
        } else {
            dynamic_field::add(&mut market.id, key, config);
        };

        event::emit(VaultAmountConfigUpdated<C> {
            min_amount,
            max_amount,
        });
    }

    /// Sets the max allowed timestamp difference (seconds) between source and dest price feeds in swaps.
    /// When set, swap aborts if |source_price_timestamp - dest_price_timestamp| > max_interval.
    /// 0 means no limit (config disabled).
    public entry fun set_swap_price_timestamp_config<L>(
        _a: &AdminCap,
        market: &mut Market<L>,
        max_interval: u64,
    ) {
        let config = SwapPriceTimestampConfig { max_interval };
        let key = SwapPriceTimestampConfigKey {};
        if (dynamic_field::exists_(&market.id, key)) {
            let existing = dynamic_field::borrow_mut(&mut market.id, key);
            *existing = config;
        } else {
            dynamic_field::add(&mut market.id, key, config);
        };

        event::emit(SwapPriceTimestampConfigUpdated {
            max_interval,
        });
    }

    public entry fun update_market_fun_mask<L>(
        _a: &AdminCap,
        market: &mut Market<L>,
        fun_mask: u256,
        _ctx: &mut TxContext,
    ) {
        market.fun_mask = fun_mask;
        // emit market fun mask updated
        event::emit(MarketFunMaskUpdated {
            fun_mask: fun_mask,
        });
    }

    #[allow(unused_variable, unused_type_parameter)]
    public entry fun reset_symbol_funding_rate<L, I, D>(
        _a: &AdminCap,
        market: &mut Market<L>,
    ) {
        abort(0)
    }

    #[allow(unused_variable, unused_type_parameter)]
    public entry fun set_symbol_funding_rate_to_value<L, I, D>(
        _a: &AdminCap,
        market: &mut Market<L>,
        value: u128,
        is_positive: bool,
    ) {
        abort(0)
    }

    entry fun set_fee_config<L>(
        _a: &AdminCap,
        market: &mut Market<L>,
        fee_rate_percent: u8,
        fee_collector: address,
        ctx: &mut TxContext,
    ) {
        // check package version
        check_version(market);
        let fee_rate = rate::from_percent(fee_rate_percent);
        validate_config_fee_rate((rate::to_raw(fee_rate) as u256));

        if (dynamic_object_field::exists_(&market.id, FEE_CONFIG_DYNAMIC_KEY)) {
            let fee_config: &mut FeeConfig = dynamic_object_field::borrow_mut(
                &mut market.id,
                FEE_CONFIG_DYNAMIC_KEY,
            );

            // Check if the new values are different from the current ones to avoid redundant updates
            let current_fee_rate = fee::get_fee_rate(fee_config);
            let current_fee_collector = fee::get_fee_collector(fee_config);

            // Only update if there's an actual change
            if (rate::to_raw(current_fee_rate) != rate::to_raw(fee_rate) ||
                current_fee_collector != fee_collector) {

                fee::set_fee_config_rate(
                    fee_config,
                    fee_rate,
                    fee_collector,
                );

                // emit fee config updated only when there's a change
                event::emit(FeeConfigUpdated<L> {
                    fee_rate_percent,
                    fee_collector,
                });
            }
        } else {
            // create new fee config only if it doesn't exist
            let fee_config = fee::new_fee_config(
                fee_rate,
                fee_collector,
                ctx,
            );
            dynamic_object_field::add(
                &mut market.id,
                FEE_CONFIG_DYNAMIC_KEY,
                fee_config,
            );

            // emit fee config updated
            event::emit(FeeConfigUpdated<L> {
                fee_rate_percent,
                fee_collector,
            });
        };
    }

    entry fun set_liquidation_fee_config<L>(
        _a: &AdminCap,
        market: &mut Market<L>,
        fee_rate: u128,
        fee_collector: address,
        ctx: &mut TxContext,
    ) {
        check_version(market);
        let fee_rate_val = rate::from_raw(fee_rate);

        if (dynamic_object_field::exists_(&market.id, LIQUIDATION_FEE_CONFIG_DYNAMIC_KEY)) {
            let config: &mut LiquidationFeeConfig = dynamic_object_field::borrow_mut(
                &mut market.id,
                LIQUIDATION_FEE_CONFIG_DYNAMIC_KEY,
            );

            fee::set_liquidation_fee_config_rate(
                config,
                fee_rate_val,
                fee_collector,
            );
        } else {
            let config = fee::new_liquidation_fee_config(
                fee_rate_val,
                fee_collector,
                ctx,
            );
            dynamic_object_field::add(
                &mut market.id,
                LIQUIDATION_FEE_CONFIG_DYNAMIC_KEY,
                config,
            );
        };

        event::emit(LiquidationFeeConfigUpdated<L> {
            fee_rate: fee_rate_val,
            fee_collector,
        });
    }

    entry fun set_order_config<L>(
        _a: &AdminCap,
        market: &mut Market<L>,
        min_fee: u64,
        min_collateral_value: u64,
        ctx: &mut TxContext,
    ) {
        // Basic sanity checks (non-zero).
        assert!(min_fee > 0, ERR_INVALID_FEE);
        assert!(min_collateral_value > 0, ERR_INVALID_COLLATERAL);

        if (dynamic_object_field::exists_(&market.id, ORDER_CONFIG_DYNAMIC_KEY)) {
            let oc: &mut OrderConfig = dynamic_object_field::borrow_mut(
                &mut market.id,
                ORDER_CONFIG_DYNAMIC_KEY,
            );

            if (oc.min_fee != min_fee || oc.min_collateral_value != min_collateral_value) {
                oc.min_fee = min_fee;
                oc.min_collateral_value = min_collateral_value;

                event::emit(OrderConfigUpdated<L> {
                    min_fee,
                    min_collateral_value,
                });
            }
        } else {
            let oc = OrderConfig {
                id: object::new(ctx),
                min_fee,
                min_collateral_value,
            };
            dynamic_object_field::add(
                &mut market.id,
                ORDER_CONFIG_DYNAMIC_KEY,
                oc,
            );

            event::emit(OrderConfigUpdated<L> {
                min_fee,
                min_collateral_value,
            });
        }
    }

    entry fun bump_market_version<L>(
        _a: &AdminCap,
        market: &mut Market<L>,
        ctx: &mut TxContext,
    ) {
        if (dynamic_object_field::exists_(&market.id, MARKET_VERSION_DYNAMIC_KEY)) {
            let mv: &mut MarketVersion = dynamic_object_field::borrow_mut(
                &mut market.id,
                MARKET_VERSION_DYNAMIC_KEY,
            );
            let old = mv.version;
            let new = old + 1;

            // Ensure we never exceed CURRENT_PACKAGE_VERSION
            assert!(new <= CURRENT_PACKAGE_VERSION, ERR_MARKET_VERSION_EXCEEDS_CURRENT);

            mv.version = new;

            event::emit(MarketVersionUpdated<L> {
                old_version: old,
                new_version: new,
            });
        } else {
            // initialize to CURRENT_PACKAGE_VERSION

            let mv = MarketVersion {
                id: object::new(ctx),
                version: CURRENT_PACKAGE_VERSION,
            };
            dynamic_object_field::add(
                &mut market.id,
                MARKET_VERSION_DYNAMIC_KEY,
                mv,
            );

            event::emit(MarketVersionUpdated<L> {
                old_version: 0,
                new_version: CURRENT_PACKAGE_VERSION,
            });
        }
    }

    // Returns the stored market version, or 0 if not initialized yet.
    public fun get_market_version<L>(market: &Market<L>): u64 {
        if (dynamic_object_field::exists_(&market.id, MARKET_VERSION_DYNAMIC_KEY)) {
            let mv: &MarketVersion = dynamic_object_field::borrow(
                &market.id,
                MARKET_VERSION_DYNAMIC_KEY,
            );
            mv.version
        } else {
            0
        }
    }

    // Validates the market’s version against CURRENT_MARKET_VERSION.
    // You can use this as a guard at the beginning of functions that require a minimum version.
    public fun check_version<L>(market: &Market<L>) {
        let v = get_market_version(market);
        assert!(v <= CURRENT_PACKAGE_VERSION, ERR_MARKET_VERSION_MISMATCH);
    }


    // add in v1.1.1
    public entry fun replace_position_config<I, D>(
        _a: &AdminCap,
        position_config: &mut WrappedPositionConfig<I, D>,
        max_leverage: u64,
        min_holding_duration: u64,
        max_reserved_multiplier: u64,
        min_collateral_value: u256,
        open_fee_bps: u128,
        decrease_fee_bps: u128,
        liquidation_threshold: u128,
        liquidation_bonus: u128,
    ) {
        position_config.inner = position::new_position_config(
            max_leverage,
            min_holding_duration,
            max_reserved_multiplier,
            min_collateral_value,
            open_fee_bps,
            decrease_fee_bps,
            liquidation_threshold,
            liquidation_bonus,
        );

        // emit position config replaced
        event::emit(PositionConfigReplaced<I, D> {
            max_leverage,
            min_holding_duration,
            max_reserved_multiplier,
            min_collateral_value,
            open_fee_bps,
            decrease_fee_bps,
            liquidation_threshold,
            liquidation_bonus,
        });
    }

    // version = 0x1
    #[allow(unused_mut_ref)]
    public entry fun add_new_referral<L>(
        market: &mut Market<L>,
        referrer: address,
        ctx: &mut TxContext,
    ) {
        assert!(market.fun_mask & FUNC_MASK_ADD_NEW_REFERRAL == 0, ERR_FUNCTION_VERSION_EXPIRED);

        let owner = tx_context::sender(ctx);
        assert!(
            !table::contains(&market.referrals, owner),
            ERR_ALREADY_HAS_REFERRAL,
        );

        let referral = referral::new_referral(referrer, market.rebate_rate);
        table::add(&mut market.referrals, owner, referral);
    }

    // version = 0x1 << 1
    #[lint_allow(self_transfer)]
    #[allow(unused_variable)]
    public entry fun open_position<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        position_config: &WrappedPositionConfig<I, D>,
        collateral_feeder: &PythFeeder,
        index_feeder: &PythFeeder,
        collateral: Coin<C>,
        fee: Coin<F>,
        trade_level: u8, // 0: not, 1: allowed, 2: must
        open_amount: u64,
        reserve_amount: u64,
        collateral_price_threshold: u256,
        limited_index_price: u256,
        ctx: &mut TxContext,
    ) {
        abort 0
    }

    // version = 0x1 << 2
    #[lint_allow(self_transfer)]
    #[allow(unused_variable)]
    public entry fun decrease_position<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        position_cap: &mut PositionCap<C, I, D>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_feeder: &PythFeeder,
        index_feeder: &PythFeeder,
        fee: Coin<F>,
        trade_level: u8,  // 0: not, 1: allowed, 2: must
        take_profit: bool,
        decrease_amount: u64,
        collateral_price_threshold: u256,
        limited_index_price: u256,
        ctx: &mut TxContext,
    ) {
        abort 0
    }

    // version = 0x1 << 3
    #[allow(unused_mut_ref)]
    public entry fun decrease_reserved_from_position<L, C, I, D>(
        clock: &Clock,
        market: &mut Market<L>,
        position_cap: &PositionCap<C, I, D>,
        reserving_fee_model: &ReservingFeeModel,
        decrease_amount: u64,
        ctx: &mut TxContext,
    ) {
        assert!(market.fun_mask & FUNC_MASK_DECREASE_RESERVED_FROM_POSITION == 0, ERR_FUNCTION_VERSION_EXPIRED);
        // check package version
        check_version(market);

        let timestamp = clock::timestamp_ms(clock) / 1000;
        let owner = tx_context::sender(ctx);

        let vault: &mut Vault<C> = bag::borrow_mut(
            &mut market.vaults,
            VaultName<C> {},
        );

        let position_name = PositionName<C, I, D> {
            id: object::uid_to_inner(&position_cap.id),
            owner,
        };
        let position: &mut Position<C> = bag::borrow_mut(
            &mut market.positions,
            position_name,
        );

        let event = pool::decrease_reserved_from_position(
            vault,
            position,
            reserving_fee_model,
            decrease_amount,
            timestamp,
        );

        // emit decrease reserved from position
        event::emit(PositionClaimed {
            position_name: option::some(position_name),
            event,
        });
    }

    // version = 0x1 << 4
    #[allow(unused_mut_ref)]
    public entry fun pledge_in_position<L, C, I, D>(
        market: &mut Market<L>,
        position_cap: &PositionCap<C, I, D>,
        pledge: Coin<C>,
        ctx: &mut TxContext,
    ) {
        assert!(market.fun_mask & FUNC_MASK_PLEDGE_IN_POSITION == 0, ERR_FUNCTION_VERSION_EXPIRED);
        // check package version
        check_version(market);

        let owner = tx_context::sender(ctx);

        let position_name = PositionName<C, I, D> {
            id: object::uid_to_inner(&position_cap.id),
            owner,
        };
        let position: &mut Position<C> = bag::borrow_mut(
            &mut market.positions,
            position_name,
        );

        let event = pool::pledge_in_position(position, coin::into_balance(pledge));

        // emit pledge in position
        event::emit(PositionClaimed {
            position_name: option::some(position_name),
            event,
        });
    }

    // version = 0x1 << 5
    public entry fun redeem_from_position<L, C, I, D>(
        clock: &Clock,
        market: &mut Market<L>,
        position_cap: &PositionCap<C, I, D>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_feeder: &PythFeeder,
        index_feeder: &PythFeeder,
        redeem_amount: u64,
        ctx: &mut TxContext,
    ) {
        abort 0
    }

    // version = 0x1 << 6
    #[allow(unused_variable, unused_type_parameter)]
    public entry fun liquidate_position<L, C, I, D>(
        clock: &Clock,
        market: &mut Market<L>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_feeder: &PythFeeder,
        index_feeder: &PythFeeder,
        owner: address,
        position_id: address,
        ctx: &mut TxContext,
    ) {
        abort 0
    }

    // version = 0x1 << 7
    public entry fun clear_closed_position<L, C, I, D>(
        market: &mut Market<L>,
        position_cap: PositionCap<C, I, D>,
        ctx: &TxContext,
    ) {
        assert!(market.fun_mask & FUNC_MASK_CLEAR_CLOSED_POSITION == 0, ERR_FUNCTION_VERSION_EXPIRED);

        let PositionCap { id } = position_cap;

        let position_name = PositionName<C, I, D> {
            owner: tx_context::sender(ctx),
            id: object::uid_to_inner(&id),
        };
        let position: Position<C> = bag::remove(
            &mut market.positions,
            position_name,
        );

        position::destroy_position(position);

        object::delete(id);
    }

    // version = 0x1 << 8
    #[lint_allow(self_transfer)]
    #[allow(unused_variable, unused_type_parameter)]
    public entry fun execute_open_position_order<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_feeder: &PythFeeder,
        index_feeder: &PythFeeder,
        owner: address,
        order_id: address,
        ctx: &mut TxContext,
    ) {
        abort 0
    }

    // version = 0x1 << 9
    #[allow(unused_variable, unused_type_parameter)]
    public entry fun execute_decrease_position_order<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_feeder: &PythFeeder,
        index_feeder: &PythFeeder,
        owner: address,
        order_id: address,
        position_id: address,
        ctx: &mut TxContext,
    ) {
        abort 0
    }

    // version = 0x1 << 10
    #[allow(unused_variable)]
    public entry fun clear_open_position_order<L, C, I, D, F>(
        market: &mut Market<L>,
        order_cap: OrderCap<C, I, D, F>,
        ctx: &mut TxContext,
    ) {
        abort 0
    }

    // version = 0x1 << 11
    #[allow(unused_variable)]
    public entry fun clear_decrease_position_order<L, C, I, D, F>(
        market: &mut Market<L>,
        order_cap: OrderCap<C, I, D, F>,
        ctx: &mut TxContext,
    ) {
        abort 0
    }

    /// === public write functions ===

    // version = 0x1 << 12
    public fun deposit<L, C>(
        market: &mut Market<L>,
        model: &RebaseFeeModel,
        deposit: Coin<C>,
        min_amount_out: u64,
        vaults_valuation: VaultsValuation,
        symbols_valuation: SymbolsValuation,
        ctx: &mut TxContext,
    ) {
        assert!(market.fun_mask & FUNC_MASK_DEPOSIT == 0, ERR_FUNCTION_VERSION_EXPIRED);

        let minter = tx_context::sender(ctx);

        let minted_coin = deposit_ptb(
            market,
            model,
            deposit,
            min_amount_out,
            vaults_valuation,
            symbols_valuation,
            ctx,
        );
        // mint to sender
        let minted = coin::into_balance(minted_coin);
        pay_from_balance(minted, minter, ctx);
    }

    // version = 0x1 << 49
    public fun deposit_ptb<L, C>(
        market: &mut Market<L>,
        model: &RebaseFeeModel,
        deposit: Coin<C>,
        min_amount_out: u64,
        vaults_valuation: VaultsValuation,
        symbols_valuation: SymbolsValuation,
        ctx: &mut TxContext,
    ): Coin<L> {
        assert!(market.fun_mask & FUNC_MASK_DEPOSIT_PTB == 0, ERR_FUNCTION_VERSION_EXPIRED);
        assert!(
            object::id(model) == market.rebase_fee_model,
            ERR_MISMATCHED_RESERVING_FEE_MODEL,
        );
        // check package version
        check_version(market);

        let minter = tx_context::sender(ctx);
        let deposit_amount = coin::value(&deposit);
        let lp_supply_amount = balance::supply_value(&market.lp_supply);
        let (
            handled_vaults,
            total_weight,
            total_vaults_value,
            market_value,
        ) = finalize_market_valuation(market, vaults_valuation, symbols_valuation);
        let (_, VaultInfo { price, value: vault_value }) = vec_map::remove(
            &mut handled_vaults,
            &type_name::get<VaultName<C>>(),
        );

        let amount_config = get_vault_amount_config<L, C>(market);

        let vault: &mut Vault<C> = bag::borrow_mut(&mut market.vaults, VaultName<C> {});

        let (mint_amount, fee_value) = pool::deposit(
            vault,
            model,
            &price,
            coin::into_balance(deposit),
            min_amount_out,
            lp_supply_amount,
            market_value,
            vault_value,
            total_vaults_value,
            total_weight,
            amount_config,
        );

        // mint to sender
        let minted = balance::increase_supply(&mut market.lp_supply, mint_amount);

        // emit deposited
        event::emit(Deposited<C> {
            minter,
            price: agg_price::price_of(&price),
            deposit_amount,
            mint_amount,
            fee_value,
        });

        coin::from_balance(minted, ctx)
    }

    // version = 0x1 << 13
    public fun withdraw<L, C>(
        market: &mut Market<L>,
        model: &RebaseFeeModel,
        burn: Coin<L>,
        min_amount_out: u64,
        vaults_valuation: VaultsValuation,
        symbols_valuation: SymbolsValuation,
        ctx: &mut TxContext,
    ) {
        assert!(market.fun_mask & FUNC_MASK_WITHDRAW == 0, ERR_FUNCTION_VERSION_EXPIRED);

        let withdrawn_coin: Coin<C> = withdraw_ptb(
            market,
            model,
            burn,
            min_amount_out,
            vaults_valuation,
            symbols_valuation,
            ctx,
        );

        let burner = tx_context::sender(ctx);

        let withdraw_amount: Balance<C> = coin::into_balance(withdrawn_coin);
        pay_from_balance(withdraw_amount, burner, ctx);
    }

    // version = 0x1 << 50
    public fun withdraw_ptb<L, C>(
        market: &mut Market<L>,
        model: &RebaseFeeModel,
        burn: Coin<L>,
        min_amount_out: u64,
        vaults_valuation: VaultsValuation,
        symbols_valuation: SymbolsValuation,
        ctx: &mut TxContext,
    ): Coin<C> {
        assert!(market.fun_mask & FUNC_MASK_WITHDRAW_PTB == 0, ERR_FUNCTION_VERSION_EXPIRED);
        assert!(
            object::id(model) == market.rebase_fee_model,
            ERR_MISMATCHED_RESERVING_FEE_MODEL,
        );
        // check package version
        check_version(market);

        let burner = tx_context::sender(ctx);
        let lp_supply_amount = balance::supply_value(&market.lp_supply);
        let (
            handled_vaults,
            total_weight,
            total_vaults_value,
            market_value,
        ) = finalize_market_valuation(market, vaults_valuation, symbols_valuation);
        let (_, VaultInfo { price, value: vault_value }) = vec_map::remove(
            &mut handled_vaults,
            &type_name::get<VaultName<C>>(),
        );

        // burn LP
        let burn_amount = balance::decrease_supply(
            &mut market.lp_supply,
            coin::into_balance(burn),
        );

        let amount_config = get_vault_amount_config<L, C>(market);

        let vault: &mut Vault<C> = bag::borrow_mut(&mut market.vaults, VaultName<C> {});

        // withdraw to burner
        let (withdraw, fee_value) = pool::withdraw(
            vault,
            model,
            &price,
            burn_amount,
            min_amount_out,
            lp_supply_amount,
            market_value,
            vault_value,
            total_vaults_value,
            total_weight,
            amount_config,
        );

        let withdraw_amount = balance::value(&withdraw);

        // emit withdrawn
        event::emit(Withdrawn<C> {
            burner,
            price: agg_price::price_of(&price),
            withdraw_amount,
            burn_amount,
            fee_value,
        });

        coin::from_balance(withdraw, ctx)
    }

    // version = 0x1 << 14
    public fun swap<L, S, D>(
        market: &mut Market<L>,
        model: &RebaseFeeModel,
        source: Coin<S>,
        min_amount_out: u64,
        vaults_valuation: VaultsValuation,
        ctx: &mut TxContext,
    ) {
        abort(0)
    }

    // version = 0x1 << 77
    public fun swap_v2<L, S, D>(
        market: &mut Market<L>,
        model: &RebaseFeeModel,
        source: Coin<S>,
        min_amount_out: u64,
        vaults_valuation: VaultsValuation,
        source_price_feeder: &PythFeederV1,
        dest_price_feeder: &PythFeederV1,
        ctx: &mut TxContext,
    ) {
        assert!(market.fun_mask & FUNC_MASK_SWAP_V2 == 0, ERR_FUNCTION_VERSION_EXPIRED);
        // check package version
        check_version(market);

        let swapper = tx_context::sender(ctx);
        let dest_coin: Coin<D> = swap_v2_ptb(
            market,
            model,
            source,
            min_amount_out,
            vaults_valuation,
            source_price_feeder,
            dest_price_feeder,
            ctx,
        );

        pay_from_balance(coin::into_balance(dest_coin), swapper, ctx);
    }

    // version = 0x1 << 77
    public fun swap_v2_ptb<L, S, D>(
        market: &mut Market<L>,
        model: &RebaseFeeModel,
        source: Coin<S>,
        min_amount_out: u64,
        vaults_valuation: VaultsValuation,
        source_price_feeder: &PythFeederV1,
        dest_price_feeder: &PythFeederV1,
        ctx: &mut TxContext,
    ): Coin<D> {
        assert!(market.fun_mask & FUNC_MASK_SWAP_V2 == 0, ERR_FUNCTION_VERSION_EXPIRED);
        // check package version
        check_version(market);
        assert!(
            object::id(model) == market.rebase_fee_model,
            ERR_MISMATCHED_RESERVING_FEE_MODEL,
        );
        assert!(
            type_name::get<S>() != type_name::get<D>(),
            ERR_SWAPPING_SAME_COINS,
        );

        let swapper = tx_context::sender(ctx);
        let source_amount = coin::value(&source);
        let timestamp = vaults_valuation.timestamp;
        let (handled_vaults, total_weight, total_vaults_value) =
            finalize_vaults_valuation(market, vaults_valuation);
        let (_, VaultInfo { price: _, value: source_vault_value }) =
            vec_map::remove(&mut handled_vaults, &type_name::get<VaultName<S>>());
        let (_, VaultInfo { price: _, value: dest_vault_value }) =
            vec_map::remove(&mut handled_vaults, &type_name::get<VaultName<D>>());

        // Enforce source/dest price timestamp difference if config is set
        let swap_ts_config = get_swap_price_timestamp_config(market);
        if (option::is_some(&swap_ts_config)) {
            let config = *option::borrow(&swap_ts_config);
            let source_ts = agg_price::get_pyth_feeder_timestamp_v1(source_price_feeder);
            let dest_ts = agg_price::get_pyth_feeder_timestamp_v1(dest_price_feeder);
            let ts_diff = if (source_ts > dest_ts) {
                source_ts - dest_ts
            } else {
                dest_ts - source_ts
            };
            assert!(ts_diff <= config.max_interval, ERR_SWAP_PRICE_TIMESTAMP_DIFF_EXCEEDED);
        };

        // Get fresh prices from price feeders with trading price config checks
        // Get market.id reference first to avoid borrow conflicts
        let market_id = &market.id;
        let source_has_trading_config = exists_trading_price_config_for_feeder(market_id, source_price_feeder);
        let dest_has_trading_config = exists_trading_price_config_for_feeder(market_id, dest_price_feeder);
        
        let source_price = {
            let source_vault: &Vault<S> = bag::borrow(&market.vaults, VaultName<S> {});
            let source_vault_price_config = pool::vault_price_config(source_vault);
            if (source_has_trading_config) {
                let trading_config = borrow_trading_price_config_for_feeder(market_id, source_price_feeder);
                agg_price::parse_pyth_feeder_with_trading_price_config_v1_1(
                    source_vault_price_config,
                    source_price_feeder,
                    timestamp,
                    trading_config.max_interval,
                    trading_config.max_confidence,
                    trading_config.use_confidence_adjusted_price,
                    trading_config.confidence_adjust_percentage,
                    true, // adjust_down = true for source, tokens sold into the pool are cheaper
                )
            } else {
                agg_price::parse_pyth_feeder_v1_1(
                    source_vault_price_config,
                    source_price_feeder,
                    timestamp,
                )
            }
        };

        let dest_price = {
            let dest_vault: &Vault<D> = bag::borrow(&market.vaults, VaultName<D> {});
            let dest_vault_price_config = pool::vault_price_config(dest_vault);
            if (dest_has_trading_config) {
                let trading_config = borrow_trading_price_config_for_feeder(market_id, dest_price_feeder);
                agg_price::parse_pyth_feeder_with_trading_price_config_v1_1(
                    dest_vault_price_config,
                    dest_price_feeder,
                    timestamp,
                    trading_config.max_interval,
                    trading_config.max_confidence,
                    trading_config.use_confidence_adjusted_price,
                    trading_config.confidence_adjust_percentage,
                    false, // adjust_down = false, tokens bought from the pool are more expensive
                )
            } else {
                agg_price::parse_pyth_feeder_v1_1(
                    dest_vault_price_config,
                    dest_price_feeder,
                    timestamp,
                )
            }
        };

        let source_amount_config = get_vault_amount_config<L, S>(market);
        let dest_amount_config = get_vault_amount_config<L, D>(market);

        // swap step 1
        let (swap_value, source_fee_value) = pool::swap_in<S>(
            bag::borrow_mut(&mut market.vaults, VaultName<S> {}),
            model,
            &source_price,
            coin::into_balance(source),
            source_vault_value,
            total_vaults_value,
            total_weight,
            source_amount_config,
        );

        // Feature 2: apply size-based swap impact fee
        let impact_fee_value = compute_swap_impact_fee_value(market, swap_value, total_vaults_value);
        let swap_value = decimal::sub(swap_value, impact_fee_value);

        // Feature 3: apply EMA volatility fee (proportional to |spot - ema| divergence)
        let volatility_fee_value = compute_ema_volatility_fee_value(
            market,
            source_price_feeder,
            dest_price_feeder,
            swap_value,
        );
        let swap_value = decimal::sub(swap_value, volatility_fee_value);

        // swap step 2
        let (receiving, dest_fee_value) = pool::swap_out<D>(
            bag::borrow_mut(&mut market.vaults, VaultName<D> {}),
            model,
            &dest_price,
            min_amount_out,
            swap_value,
            dest_vault_value,
            total_vaults_value,
            total_weight,
            dest_amount_config,
        );

        let dest_amount = balance::value(&receiving);

        // emit swapped (include impact fee and volatility fee in reported fee total)
        event::emit(Swapped<S, D> {
            swapper,
            source_price: agg_price::price_of(&source_price),
            dest_price: agg_price::price_of(&dest_price),
            source_amount,
            dest_amount,
            fee_value: decimal::add(
                decimal::add(decimal::add(source_fee_value, dest_fee_value), impact_fee_value),
                volatility_fee_value,
            ),
        });

        coin::from_balance(receiving, ctx)
    }

    // version = 0x1 << 15
    public fun create_vaults_valuation<L>(
        clock: &Clock,
        market: &mut Market<L>,
    ): VaultsValuation {
        assert!(market.fun_mask & FUNC_MASK_CREATE_VAULTS_VALUATION == 0, ERR_FUNCTION_VERSION_EXPIRED);
        assert!(!market.vaults_locked, ERR_MARKET_ALREADY_LOCKED);
        // lock to avoid re-valuation
        market.vaults_locked = true;

        VaultsValuation {
            timestamp: clock::timestamp_ms(clock) / 1000,
            num: bag::length(&market.vaults),
            handled: vec_map::empty(),
            total_weight: decimal::zero(),
            value: decimal::zero(),
        }
    }

    // version = 0x1 << 16
    public fun create_symbols_valuation<L>(
        clock: &Clock,
        market: &mut Market<L>,
    ): SymbolsValuation {
        assert!(market.fun_mask & FUNC_MASK_CREATE_SYMBOLS_VALUATION == 0, ERR_FUNCTION_VERSION_EXPIRED);
        assert!(!market.symbols_locked, ERR_MARKET_ALREADY_LOCKED);
        // lock to avoid re-valuation
        market.symbols_locked = true;

        SymbolsValuation {
            timestamp: clock::timestamp_ms(clock) / 1000,
            num: bag::length(&market.symbols),
            lp_supply_amount: lp_supply_amount(market),
            handled: vec_set::empty(),
            value: sdecimal::zero(),
        }
    }

    // version = 0x1 << 17
    #[allow(unused_variable, unused_type_parameter)]
    public fun valuate_vault<L, C>(
        market: &mut Market<L>,
        model: &ReservingFeeModel,
        feeder: &PythFeeder,
        vaults_valuation: &mut VaultsValuation,
    ) {
        abort 0
    }

    // version = 0x1 << 18
    #[allow(unused_variable, unused_type_parameter)]
    public fun valuate_symbol<L, I, D>(
        market: &mut Market<L>,
        funding_fee_model: &FundingFeeModel,
        feeder: &PythFeeder,
        valuation: &mut SymbolsValuation,
    ) {
        abort 0
    }

    // === v1_1 functions ===

    public entry fun add_new_vault_v1_1<L, C>(
        _a: &AdminCap,
        market: &mut Market<L>,
        weight: u256,
        max_interval: u64,
        max_price_confidence: u64,
        coin_metadata: &CoinMetadata<C>,
        feeder: &PythFeederV1,
        param_multiplier: u256,
        ctx: &mut TxContext,
    ) {
        // create reserving fee model
        let model_id = model::create_reserving_fee_model(
            decimal::from_raw(param_multiplier),
            ctx,
        );

        let vault = pool::new_vault<C>(
            weight,
            model_id,
            agg_price::new_agg_price_config_v1_1(
                max_interval,
                max_price_confidence,
                coin_metadata,
                feeder,
            ),
        );
        bag::add(&mut market.vaults, VaultName<C> {}, vault);
        
        // emit vault created
        event::emit(VaultCreated<C> {});
    }

    public entry fun add_new_vault_v1_1_with_currency<L, C>(
        _a: &AdminCap,
        market: &mut Market<L>,
        weight: u256,
        max_interval: u64,
        max_price_confidence: u64,
        currency: &Currency<C>,
        feeder: &PythFeederV1,
        param_multiplier: u256,
        ctx: &mut TxContext,
    ) {
        // create reserving fee model
        let model_id = model::create_reserving_fee_model(
            decimal::from_raw(param_multiplier),
            ctx,
        );

        let vault = pool::new_vault<C>(
            weight,
            model_id,
            agg_price::new_agg_price_config_v1_1_from_currency(
                max_interval,
                max_price_confidence,
                currency,
                feeder,
            ),
        );
        bag::add(&mut market.vaults, VaultName<C> {}, vault);
        
        // emit vault created
        event::emit(VaultCreated<C> {});
    }

    public entry fun add_new_symbol_v1_1<L, I, D>(
        _a: &AdminCap,
        market: &mut Market<L>,
        max_interval: u64,
        max_price_confidence: u64,
        coin_metadata: &CoinMetadata<I>,
        feeder: &PythFeederV1,
        param_multiplier: u256,
        param_max: u128,
        max_leverage: u64,
        min_holding_duration: u64,
        max_reserved_multiplier: u64,
        min_collateral_value: u256,
        open_fee_bps: u128,
        decrease_fee_bps: u128,
        liquidation_threshold: u128,
        liquidation_bonus: u128,
        ctx: &mut TxContext,
    ) {
        // create funding fee model
        let model_id = model::create_funding_fee_model(
            decimal::from_raw(param_multiplier),
            rate::from_raw(param_max),
            ctx,
        );

        // create public position config
        transfer::share_object(
            WrappedPositionConfig<I, D> {
                id: object::new(ctx),
                enabled: true,
                inner: position::new_position_config(
                    max_leverage,
                    min_holding_duration,
                    max_reserved_multiplier,
                    min_collateral_value,
                    open_fee_bps,
                    decrease_fee_bps,
                    liquidation_threshold,
                    liquidation_bonus,
                ),
            }
        );

        let symbol = pool::new_symbol(
            model_id,
            agg_price::new_agg_price_config_v1_1(
                max_interval,
                max_price_confidence,
                coin_metadata,
                feeder,
            ),
        );
        bag::add(&mut market.symbols, SymbolName<I, D> {}, symbol);

        // emit symbol created
        event::emit(SymbolCreated<I, D> {});
    }

    public entry fun add_new_symbol_v1_1_with_currency<L, I, D>(
        _a: &AdminCap,
        market: &mut Market<L>,
        max_interval: u64,
        max_price_confidence: u64,
        currency: &Currency<I>,
        feeder: &PythFeederV1,
        param_multiplier: u256,
        param_max: u128,
        max_leverage: u64,
        min_holding_duration: u64,
        max_reserved_multiplier: u64,
        min_collateral_value: u256,
        open_fee_bps: u128,
        decrease_fee_bps: u128,
        liquidation_threshold: u128,
        liquidation_bonus: u128,
        ctx: &mut TxContext,
    ) {
        // create funding fee model
        let model_id = model::create_funding_fee_model(
            decimal::from_raw(param_multiplier),
            rate::from_raw(param_max),
            ctx,
        );

        // create public position config
        transfer::share_object(
            WrappedPositionConfig<I, D> {
                id: object::new(ctx),
                enabled: true,
                inner: position::new_position_config(
                    max_leverage,
                    min_holding_duration,
                    max_reserved_multiplier,
                    min_collateral_value,
                    open_fee_bps,
                    decrease_fee_bps,
                    liquidation_threshold,
                    liquidation_bonus,
                ),
            }
        );

        let symbol = pool::new_symbol(
            model_id,
            agg_price::new_agg_price_config_v1_1_from_currency(
                max_interval,
                max_price_confidence,
                currency,
                feeder,
            ),
        );
        bag::add(&mut market.symbols, SymbolName<I, D> {}, symbol);

        // emit symbol created
        event::emit(SymbolCreated<I, D> {});
    }

    // version = 0x1 << 19
    #[lint_allow(self_transfer)]
    #[allow(unused_variable, unused_type_parameter)]
    public entry fun open_position_v1_1<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        position_config: &WrappedPositionConfig<I, D>,
        collateral_feeder: &PythFeederV1,
        index_feeder: &PythFeederV1,
        collateral: Coin<C>,
        fee: Coin<F>,
        trade_level: u8, // 0: not, 1: allowed, 2: must
        open_amount: u64,
        reserve_amount: u64,
        collateral_price_threshold: u256,
        limited_index_price: u256,
        ctx: &mut TxContext,
    ) {
        abort 0
    }

    // version = 0x1 << 20
    #[lint_allow(self_transfer)]
    #[allow(unused_mut_ref, unused_variable, unused_type_parameter)]
    public entry fun decrease_position_v1_1<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        position_cap: &mut PositionCap<C, I, D>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_feeder: &PythFeederV1,
        index_feeder: &PythFeederV1,
        fee: Coin<F>,
        trade_level: u8,  // 0: not, 1: allowed, 2: must
        take_profit: bool,
        decrease_amount: u64,
        collateral_price_threshold: u256,
        limited_index_price: u256,
        ctx: &mut TxContext,
    ) {
        abort 0
    }

    // version = 0x1 << 21
    public entry fun redeem_from_position_v1_1<L, C, I, D>(
        clock: &Clock,
        market: &mut Market<L>,
        position_cap: &PositionCap<C, I, D>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_feeder: &PythFeederV1,
        index_feeder: &PythFeederV1,
        redeem_amount: u64,
        ctx: &mut TxContext,
    ) {
        assert!(market.fun_mask & FUNC_MASK_REDEEM_POSITION_V1_1 == 0, ERR_FUNCTION_VERSION_EXPIRED);
        assert!(!market.vaults_locked && !market.symbols_locked, ERR_MARKET_ALREADY_LOCKED);
        // check package version
        check_version(market);

        let timestamp = clock::timestamp_ms(clock) / 1000;
        let owner = tx_context::sender(ctx);
        let lp_supply_amount = lp_supply_amount(market);
        let long = parse_direction<D>();
        // update symbol oi funding if shared funding state is enabled
        let oi_funding_enabled = update_symbol_oi_funding<L, I>(market, timestamp);

        let vault: &mut Vault<C> = bag::borrow_mut(
            &mut market.vaults,
            VaultName<C> {},
        );
        let symbol: &mut Symbol = bag::borrow_mut(
            &mut market.symbols,
            SymbolName<I, D> {},
        );

        let position_name = PositionName<C, I, D> {
            id: object::uid_to_inner(&position_cap.id),
            owner,
        };
        let position: &mut Position<C> = bag::borrow_mut(
            &mut market.positions,
            position_name,
        );

        let collateral_price = agg_price::parse_pyth_feeder_v1_1(
            pool::vault_price_config(vault),
            collateral_feeder,
            timestamp,
        );

        // for redeem from position, we don't use trading price config to allow older prices to be used
        let index_price = agg_price::parse_pyth_feeder_v1_1(
            pool::symbol_price_config(symbol),
            index_feeder,
            timestamp,
        );

        let (redeem, event) = pool::redeem_from_position_v1(
            vault,
            symbol,
            position,
            reserving_fee_model,
            funding_fee_model,
            &collateral_price,
            &index_price,
            long,
            redeem_amount,
            lp_supply_amount,
            timestamp,
            oi_funding_enabled,
        );

        pay_from_balance(redeem, owner, ctx);

        // emit redeem from position
        event::emit(PositionClaimed {
            position_name: option::some(position_name),
            event,
        });
    }

    // version = 0x1 << 22
    // deprecated: use liquidate_position_v3_1
    #[allow(unused_variable, unused_type_parameter)]
    public entry fun liquidate_position_v1_1<L, C, I, D>(
        clock: &Clock,
        market: &mut Market<L>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_feeder: &PythFeederV1,
        index_feeder: &PythFeederV1,
        owner: address,
        position_id: address,
        ctx: &mut TxContext,
    ) {
        abort(0)
    }

    // version = 0x1 << 23
    // deprecated
    #[lint_allow(self_transfer)]
    public entry fun execute_open_position_order_v1_1<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_feeder: &PythFeederV1,
        index_feeder: &PythFeederV1,
        owner: address,
        order_id: address,
        ctx: &mut TxContext,
    ) {
        abort(0)
    }

    // version = 0x1 << 24
    // deprecated
    public entry fun execute_decrease_position_order_v1_1<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_feeder: &PythFeederV1,
        index_feeder: &PythFeederV1,
        owner: address,
        order_id: address,
        position_id: address,
        ctx: &mut TxContext,
    ) {
        abort(0)
    }

    // version = 0x1 << 25
    public entry fun clear_open_position_order_v1_1<L, C, I, D, F>(
        market: &mut Market<L>,
        order_cap: OrderCap<C, I, D, F>,
        ctx: &mut TxContext,
    ) {
        abort(0)
    }

    // version = 0x1 << 26
    public entry fun clear_decrease_position_order_v1_1<L, C, I, D, F>(
        market: &mut Market<L>,
        order_cap: OrderCap<C, I, D, F>,
        ctx: &mut TxContext,
    ) {
        abort(0)
    }

    // version = 0x1 << 27
    public fun valuate_vault_v1_1<L, C>(
        market: &mut Market<L>,
        model: &ReservingFeeModel,
        feeder: &PythFeederV1,
        vaults_valuation: &mut VaultsValuation,
    ) {
        assert!(market.fun_mask & FUNC_MASK_VALUATE_VAULT_V1_1 == 0, ERR_FUNCTION_VERSION_EXPIRED);
        let timestamp = vaults_valuation.timestamp;

        let vault: &mut Vault<C> = bag::borrow_mut(&mut market.vaults, VaultName<C> {});
        let vault_name = type_name::get<VaultName<C>>();
        assert!(
            !vec_map::contains(&vaults_valuation.handled, &vault_name),
            ERR_VAULT_ALREADY_HANDLED,
        );

        let price = agg_price::parse_pyth_feeder_v1_1(
            pool::vault_price_config(vault),
            feeder,
            timestamp,
        );
        let value = pool::valuate_vault(vault, model, &price, timestamp);
        vaults_valuation.value = decimal::add(vaults_valuation.value, value);
        vaults_valuation.total_weight = decimal::add(
            vaults_valuation.total_weight,
            pool::vault_weight(vault),
        );

        // update handled vault
        vec_map::insert(
            &mut vaults_valuation.handled,
            vault_name,
            VaultInfo { price, value },
        );
    }

    // version = 0x1 << 28
    public fun valuate_symbol_v1_1<L, I, D>(
        market: &mut Market<L>,
        funding_fee_model: &FundingFeeModel,
        feeder: &PythFeederV1,
        valuation: &mut SymbolsValuation,
    ) {
        abort 0
    }

    // version = 0x1 << 82
    public fun valuate_symbol_v2<L, I, D>(
        market: &mut Market<L>,
        funding_fee_model: &FundingFeeModel,
        feeder: &PythFeederV1,
        valuation: &mut SymbolsValuation,
    ) {
        assert!(market.fun_mask & FUNC_MASK_VALUATE_SYMBOL_V2 == 0, ERR_FUNCTION_VERSION_EXPIRED);
        // check package version
        check_version(market);

        let timestamp = valuation.timestamp;
        let oi_funding_updated = update_symbol_oi_funding<L, I>(market, timestamp);
        let long = parse_direction<D>();

        let symbol: &mut Symbol = bag::borrow_mut(&mut market.symbols, SymbolName<I, D> {});
        let symbol_name = type_name::get<SymbolName<I, D>>();
        assert!(
            !vec_set::contains(&valuation.handled, &symbol_name),
            ERR_SYMBOL_ALREADY_HANDLED,
        );

        let price = agg_price::parse_pyth_feeder_v1_1(
            pool::symbol_price_config(symbol),
            feeder,
            timestamp,
        );

        // If OI funding updated symbol state to `timestamp`, avoid normal funding refresh now.
        let symbol_valuation = if (oi_funding_updated) {
            pool::valuate_symbol_after_oi_funding_update(symbol)
        } else {
            pool::valuate_symbol(
                symbol,
                funding_fee_model,
                &price,
                long,
                valuation.lp_supply_amount,
                timestamp,
            )
        };

        valuation.value = sdecimal::add(
            valuation.value,
            symbol_valuation
        );

        // update handled symbol
        vec_set::insert(&mut valuation.handled, symbol_name);
    }

    // v1_2 functions
    // version = 0x1 << 29
    #[lint_allow(self_transfer)]
    public entry fun open_position_v1_2<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        position_config: &WrappedPositionConfig<I, D>,
        collateral_feeder: &PythFeederV1,
        index_feeder: &PythFeederV1,
        collateral: Coin<C>,
        fee: Coin<F>,
        trade_level: u8, // 0: not, 1: allowed, 2: must
        open_amount: u64,
        reserve_amount: u64,
        collateral_price_threshold: u256,
        limited_index_price: u256,
        is_limit_order: bool,
        ctx: &mut TxContext,
    ) {
        abort 0
    }

    // version = 0x1 << 30
    #[lint_allow(self_transfer)]
    #[allow(unused_mut_ref)]
    public entry fun decrease_position_v1_2<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        position_cap: &mut PositionCap<C, I, D>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_feeder: &PythFeederV1,
        index_feeder: &PythFeederV1,
        fee: Coin<F>,
        trade_level: u8,  // 0: not, 1: allowed, 2: must
        take_profit: bool,
        decrease_amount: u64,
        collateral_price_threshold: u256,
        limited_index_price: u256,
        is_limit_order: bool,
        ctx: &mut TxContext,
    ) {
        abort 0
    }

    // v1_3 functions
    // version = 0x1 << 31
    #[lint_allow(self_transfer)]
    public entry fun open_position_v1_3<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        position_config: &WrappedPositionConfig<I, D>,
        collateral_feeder: &PythFeederV1,
        index_feeder: &PythFeederV1,
        collateral: Coin<C>,
        fee: Coin<F>,
        trade_level: u8, // 0: not, 1: allowed, 2: must
        open_amount: u64,
        reserve_amount: u64,
        collateral_price_threshold: u256,
        limited_index_price: u256,
        is_limit_order: bool,
        sudo_card: &SudoCard,
        ctx: &mut TxContext,
    ) {
        abort 0
    }

    // version = 0x1 << 32
    #[lint_allow(self_transfer)]
    #[allow(unused_mut_ref)]
    public entry fun decrease_position_v1_3<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        position_cap: &mut PositionCap<C, I, D>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_feeder: &PythFeederV1,
        index_feeder: &PythFeederV1,
        fee: Coin<F>,
        trade_level: u8,  // 0: not, 1: allowed, 2: must
        take_profit: bool,
        decrease_amount: u64,
        collateral_price_threshold: u256,
        limited_index_price: u256,
        is_limit_order: bool,
        sudo_card: &SudoCard,
        ctx: &mut TxContext,
    ) {
        abort 0
    }

    // version = 0x1 << 33
    #[lint_allow(self_transfer)]
    #[allow(unused_mut_ref, unused_variable)]
    public entry fun admin_decrease_position_v1_2<L, C, I, D, F>(
        _a: &AdminCap,
        _clock: &Clock,
        _market: &mut Market<L>,
        _position_cap: &mut PositionCap<C, I, D>,
        _reserving_fee_model: &ReservingFeeModel,
        _funding_fee_model: &FundingFeeModel,
        _collateral_feeder: &PythFeederV1,
        _index_feeder: &PythFeederV1,
        fee: Coin<F>,
        _trade_level: u8,  // 0: not, 1: allowed, 2: must
        _decrease_amount: u64,
        _collateral_price_threshold: u256,
        owner: address,
        _ctx: &mut TxContext,
    ) {
        abort 0

    }

    // version = 0x1 << 34
    #[allow(unused_variable)]
    public entry fun admin_clear_closed_position<L, C, I, D>(
        _a: &AdminCap,
        owner: address,
        market: &mut Market<L>,
        position_cap: PositionCap<C, I, D>,
        _ctx: &TxContext,
    ) {
        assert!(market.fun_mask & FUNC_MASK_ADMIN_CLEAR_CLOSED_POSITION == 0, ERR_FUNCTION_VERSION_EXPIRED);

        // deprecated, should do nothing
        let PositionCap { id } = position_cap;

        let position_name = PositionName<C, I, D> {
            id: object::uid_to_inner(&id),
            owner,
        };

        let position: Position<C> = bag::remove(
            &mut market.positions,
            position_name,
        );

        position::destroy_position(position);

        object::delete(id);
    }

    // version = 0x1 << 35
    #[lint_allow(self_transfer)]
    #[allow(unused_mut_ref)]
    public entry fun admin_decrease_position_v1_3<L, C, I, D, F>(
        _a: &AdminCap,
        clock: &Clock,
        market: &mut Market<L>,
        position_id: address,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_feeder: &PythFeederV1,
        index_feeder: &PythFeederV1,
        fee: Coin<F>,
        trade_level: u8,  // 0: not, 1: allowed, 2: must
        decrease_amount: u64,
        collateral_price_threshold: u256,
        owner: address,
        ctx: &mut TxContext,
    ) {
        assert!(market.fun_mask & FUNC_MASK_ADMIN_DECREASE_POSITION_V1_3 == 0, ERR_FUNCTION_VERSION_EXPIRED);
        assert!(!market.vaults_locked && !market.symbols_locked, ERR_MARKET_ALREADY_LOCKED);
        assert!(type_name::get<SUI>() == type_name::get<F>(), ERR_UNSUPPORTED_FEE_COIN);

        // check package version
        check_version(market);

        let timestamp = clock::timestamp_ms(clock) / 1000;
        let oi_funding_enabled = update_symbol_oi_funding<L, I>(market, timestamp);
        let lp_supply_amount = lp_supply_amount(market);
        let long = parse_direction<D>();

        let symbol: &mut Symbol = bag::borrow_mut(
            &mut market.symbols,
            SymbolName<I, D> {},
        );

        let position_name = PositionName<C, I, D> {
            id: object::id_from_address(position_id),
            owner,
        };

        let collateral_price_threshold = decimal::from_raw(collateral_price_threshold);
        let (referral_rate, referrer) = get_referral_data(&market.referrals, owner);

        assert!(trade_level > 0, ERR_CAN_NOT_TRADE_IMMEDIATELY);

        let index_price = get_index_price_v1(&market.id, pool::symbol_price_config(symbol), index_feeder, timestamp, true, long);

        let vault: &mut Vault<C> = bag::borrow_mut(
            &mut market.vaults,
            VaultName<C> {},
        );
        let position: &mut Position<C> = bag::borrow_mut(
            &mut market.positions,
            position_name,
        );

        let collateral_price = agg_price::parse_pyth_feeder_v1_1(
            pool::vault_price_config(vault),
            collateral_feeder,
            timestamp,
        );

        let fee_config: &FeeConfig =
            dynamic_object_field::borrow(&market.id, FEE_CONFIG_DYNAMIC_KEY);
        let instant_exit_fee_config = position::clone_position_instant_exit_fee_config(
            &get_symbol_instant_exit_fee_config<I, D>(&market.id),
        );
        let (rebate_rate, referrer) = get_referral_data(&market.referrals, owner);
        let result = pool::decrease_position_v2_1(
            vault,
            symbol,
            fee_config,
            position,
            reserving_fee_model,
            funding_fee_model,
            &collateral_price,
            &index_price,
            collateral_price_threshold,
            rebate_rate,
            option::none(),
            long,
            decrease_amount,
            lp_supply_amount,
            &instant_exit_fee_config,
            timestamp,
            referrer,
            oi_funding_enabled,
        );

        let (to_trader,referral_rebate, fee_rebate, scard_rebate, event) =
            pool::unwrap_decrease_position_result_v2<C>(result);

        pay_from_balance(to_trader, owner, ctx);
        pay_from_balance(referral_rebate, referrer, ctx);
        pay_from_balance(fee_rebate, fee::get_fee_collector(fee_config), ctx);
        pay_from_balance(scard_rebate, fee::get_fee_collector(fee_config), ctx);

        transfer::public_transfer(fee, owner);

        // emit decrease position
        event::emit(PositionClaimed {
            position_name: option::some(position_name),
            event,
        });
    }

    // version = 0x1 << 36
    public entry fun admin_clear_closed_position_v1_1<L, C, I, D>(
        _a: &AdminCap,
        owner: address,
        market: &mut Market<L>,
        position_id: address,
        _ctx: &TxContext,
    ) {
        assert!(market.fun_mask & FUNC_MASK_ADMIN_CLEAR_CLOSED_POSITION_V1_1 == 0, ERR_FUNCTION_VERSION_EXPIRED);

        let position_name = PositionName<C, I, D> {
            owner: owner,
            id: object::id_from_address(position_id),
        };
        let position: Position<C> = bag::remove(
            &mut market.positions,
            position_name,
        );

        position::destroy_position(position);

        // cannot delete object with cap id
    }

    // version = 0x1 << 37
    public entry fun admin_remove_symbol_from_bag<L, I, D>(
        _a: &AdminCap,
        market: &mut Market<L>,
        _ctx: &TxContext,
    ) {
        assert!(market.fun_mask & FUNC_MASK_ADMIN_REMOVE_SYMBOL_FROM_BAG == 0, ERR_FUNCTION_VERSION_EXPIRED);

        let removed_symbol: Symbol = bag::remove(
            &mut market.symbols,
            SymbolName<I, D> {},
        );

        let agg_price_config = pool::destroy_symbol(removed_symbol);

        // use_price_config to consume the variable returned
        agg_price::use_price_config(agg_price_config);

        // emit symbol removed
        event::emit(SymbolRemoved<I, D> {});
    }

    // version = 0x1 << 38
    public entry fun admin_remove_vault_from_bag<L, C>(
        _a: &AdminCap,
        market: &mut Market<L>,
        _ctx: &TxContext,
    ) {
        assert!(market.fun_mask & FUNC_MASK_ADMIN_REMOVE_VAULT_FROM_BAG == 0, ERR_FUNCTION_VERSION_EXPIRED);

        let removed_vault: Vault<C> = bag::remove(
            &mut market.vaults,
            VaultName<C> {},
        );

        let agg_price_config = pool::destroy_vault(removed_vault);

        // use_price_config to consume the variable returned
        agg_price::use_price_config(agg_price_config);

        // emit vault removed
        event::emit(VaultRemoved<C> {});
    }

    // version = 0x1 << 39
    // only empty vault if vault value is <= 1 USD
    public entry fun admin_empty_vault<L, C>(
        _a: &AdminCap,
        market: &mut Market<L>,
        feeder: &PythFeederV1,
        timestamp: u64,
        ctx: &mut TxContext,
    ) {
        assert!(market.fun_mask & FUNC_MASK_ADMIN_EMPTY_VAULT == 0, ERR_FUNCTION_VERSION_EXPIRED);

        let vault: &mut Vault<C> = bag::borrow_mut(
            &mut market.vaults,
            VaultName<C> {},
        );

        let vault_liquidity_amount: u64 = pool::vault_liquidity_amount(vault);
        let vault_reserved_amount: u64 = pool::vault_reserved_amount(vault);

        assert!(vault_reserved_amount == 0, ERR_VAULT_RESERVED_AMOUNT_NOT_ZERO);

        if (vault_liquidity_amount > 0) {
            // Get the USD value of the balance
            let vault_price_config = pool::vault_price_config(vault);
            let price = agg_price::parse_pyth_feeder_v1_1(vault_price_config, feeder, timestamp);
            let usd_value = agg_price::coins_to_value(&price, vault_liquidity_amount);
            let vault_withdrawal_usd_threshold = decimal::from_u64(MAX_ADMIN_WITHDRAWABLE_USD_VALUE);

            // If USD value is <= 1, withdraw all and return to sender
            if (decimal::le(&usd_value, &vault_withdrawal_usd_threshold)) {
                let vault_liquidity: &mut Balance<C> = pool::vault_liquidity(vault);
                let withdrawn = balance::withdraw_all(vault_liquidity);
                transfer::public_transfer(
                    coin::from_balance(withdrawn, ctx),
                    tx_context::sender(ctx)
                );
            } else {
                // Otherwise, fail the call
                assert!(false, ERR_VAULT_VAULE_TOO_LARGE_TO_EMPTY);
            }
        };

        // emit vault emptied with amount
        event::emit(VaultEmptied<C> {
            withdrawn_amount: vault_liquidity_amount,
        });
    }

    // version = 0x1 << 40
    public fun admin_add_liquidity_to_vault<L, C>(
        _a: &AdminCap,
        market: &mut Market<L>,
        deposit: Coin<C>,
        ctx: &mut TxContext,
    ) {
        assert!(market.fun_mask & FUNC_MASK_ADMIN_ADD_LIQUIDITY_TO_VAULT == 0, ERR_FUNCTION_VERSION_EXPIRED);

        let depositer = tx_context::sender(ctx);
        let deposit_amount = coin::value(&deposit);

        let vault: &mut Vault<C> = bag::borrow_mut(&mut market.vaults, VaultName<C> {});

        let (_, after_liquidity) = pool::admin_add_liquidity_to_vault(
            _a,
            vault,
            coin::into_balance(deposit),
        );

        // emit AdminLiquidityAdded
        event::emit(AdminLiquidityAdded<C> {
            depositer,
            deposit_amount,
            after_liquidity,
        });
    }

    // version = 0x1 << 73
    public entry fun admin_deposit_to_loss_protection_vault<L, C>(
        _a: &AdminCap,
        market: &mut Market<L>,
        deposit: Coin<C>,
        ctx: &mut TxContext,
    ) {
        assert!(market.fun_mask & FUNC_MASK_ADMIN_DEPOSIT_TO_LOSS_PROTECTION_VAULT == 0, ERR_FUNCTION_VERSION_EXPIRED);

        let depositer = tx_context::sender(ctx);
        let deposit_amount = coin::value(&deposit);
        assert!(deposit_amount > 0, ERR_INVALID_DEPOSIT_AMOUNT);

        // Check if loss protection vault exists for this collateral
        let vault_name = LossProtectionVaultName<C> {};
        assert!(
            dynamic_object_field::exists_(&market.id, vault_name),
            ERR_LOSS_PROTECTION_VAULT_NOT_EXISTS,
        );

        let config: &mut LossProtectionVaultConfig<C> = dynamic_object_field::borrow_mut(&mut market.id, vault_name);
        
        // Deposit to loss protection vault
        pool::deposit_to_loss_protection_vault(&mut config.vault, coin::into_balance(deposit));
        let after_balance = pool::loss_protection_vault_value(&config.vault);

        // emit LossProtectionVaultDeposited
        event::emit(LossProtectionVaultDeposited<C> {
            depositer,
            deposit_amount,
            after_balance,
        });
    }

    // version = 0x1 << 74
    public entry fun admin_withdraw_from_loss_protection_vault<L, C>(
        _a: &AdminCap,
        market: &mut Market<L>,
        withdraw_amount: u64,
        ctx: &mut TxContext,
    ) {
        assert!(market.fun_mask & FUNC_MASK_ADMIN_WITHDRAW_FROM_LOSS_PROTECTION_VAULT == 0, ERR_FUNCTION_VERSION_EXPIRED);

        let withdrawer = tx_context::sender(ctx);
        assert!(withdraw_amount > 0, ERR_INVALID_WITHDRAW_AMOUNT);

        // Check if loss protection vault exists for this collateral
        let vault_name = LossProtectionVaultName<C> {};
        assert!(
            dynamic_object_field::exists_(&market.id, vault_name),
            ERR_LOSS_PROTECTION_VAULT_NOT_EXISTS,
        );

        let config: &mut LossProtectionVaultConfig<C> = dynamic_object_field::borrow_mut(&mut market.id, vault_name);
        
        let current_balance = pool::loss_protection_vault_value(&config.vault);
        assert!(withdraw_amount <= current_balance, ERR_INSUFFICIENT_VAULT_BALANCE);
        
        // Withdraw from loss protection vault
        let withdrawn = pool::withdraw_from_loss_protection_vault(&mut config.vault, withdraw_amount);
        
        let after_balance = pool::loss_protection_vault_value(&config.vault);

        // Transfer withdrawn coins to withdrawer
        transfer::public_transfer(coin::from_balance(withdrawn, ctx), withdrawer);

        // emit LossProtectionVaultWithdrawn
        event::emit(LossProtectionVaultWithdrawn<C> {
            withdrawer,
            withdraw_amount,
            after_balance,
        });
    }

    // version = 0x1 << 75
    public entry fun admin_update_loss_protection_vault_config<L, C>(
        _a: &AdminCap,
        market: &mut Market<L>,
        liquidation_percentage: u128,
        loss_percentage: u128,
    ) {
        assert!(market.fun_mask & FUNC_MASK_ADMIN_UPDATE_LOSS_PROTECTION_VAULT_CONFIG == 0, ERR_FUNCTION_VERSION_EXPIRED);

        // Check if loss protection vault exists for this collateral
        let vault_name = LossProtectionVaultName<C> {};
        assert!(
            dynamic_object_field::exists_(&market.id, vault_name),
            ERR_LOSS_PROTECTION_VAULT_NOT_EXISTS,
        );

        // Validate percentages are between 0 and 1
        let liquidation_rate = rate::from_raw(liquidation_percentage);
        let loss_rate = rate::from_raw(loss_percentage);
        assert!(
            rate::ge(&liquidation_rate, &rate::zero()) && rate::le(&liquidation_rate, &rate::one()),
            ERR_INVALID_LOSS_PROTECTION_PERCENTAGE,
        );
        assert!(
            rate::ge(&loss_rate, &rate::zero()) && rate::le(&loss_rate, &rate::one()),
            ERR_INVALID_LOSS_PROTECTION_PERCENTAGE,
        );

        let config: &mut LossProtectionVaultConfig<C> = dynamic_object_field::borrow_mut(&mut market.id, vault_name);
        
        // Update percentages
        config.liquidation_percentage = liquidation_rate;
        config.loss_percentage = loss_rate;

        // emit LossProtectionVaultConfigUpdated
        event::emit(LossProtectionVaultConfigUpdated<C> {
            liquidation_percentage: liquidation_rate,
            loss_percentage: loss_rate,
        });
    }

    // version = 0x1 << 76
    public entry fun admin_set_loss_protection_vault_enabled<L, C>(
        _a: &AdminCap,
        market: &mut Market<L>,
        enabled: bool,
    ) {
        assert!(market.fun_mask & FUNC_MASK_ADMIN_SET_LOSS_PROTECTION_VAULT_ENABLED == 0, ERR_FUNCTION_VERSION_EXPIRED);

        // Check if loss protection vault exists for this collateral
        let vault_name = LossProtectionVaultName<C> {};
        assert!(
            dynamic_object_field::exists_(&market.id, vault_name),
            ERR_LOSS_PROTECTION_VAULT_NOT_EXISTS,
        );

        let config: &mut LossProtectionVaultConfig<C> = dynamic_object_field::borrow_mut(&mut market.id, vault_name);
        
        // Update enabled flag
        config.enabled = enabled;

        // emit LossProtectionVaultEnabledUpdated
        event::emit(LossProtectionVaultEnabledUpdated<C> {
            enabled,
        });
    }

    // version = 0x1 << 41
    // deprecated due to sudo card arg issue
    #[lint_allow(self_transfer)]
    #[allow(unused_variable, unused_type_parameter)]
    public entry fun execute_open_position_order_v1_2<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_feeder: &PythFeederV1,
        index_feeder: &PythFeederV1,
        sudo_card: &SudoCard,
        owner: address,
        order_id: address,
        ctx: &mut TxContext,
    ) {
        abort 0
    }

    // version = 0x1 << 42
    // deprecated due to sudo card arg issue
    #[allow(unused_variable, unused_type_parameter)]
    public entry fun execute_decrease_position_order_v1_2<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_feeder: &PythFeederV1,
        index_feeder: &PythFeederV1,
        sudo_card: &SudoCard,
        owner: address,
        order_id: address,
        position_id: address,
        ctx: &mut TxContext,
    ) {
        abort 0
    }

    // === v2 market methods ===

    // open position common v2 supports market order
    #[lint_allow(self_transfer)]
    #[allow(unused_mut_ref)]
    fun open_position_common_v2<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        position_config: &WrappedPositionConfig<I, D>,
        collateral_feeder: &PythFeederV1,
        index_feeder: &PythFeederV1,
        collateral: Coin<C>,
        fee: Coin<F>,
        trade_level: u8,
        open_amount: u64,
        reserve_amount: u64,
        collateral_price_threshold: u256,
        limited_index_price: u256,
        index_price_threshold: u256,
        scard_rebate_rate: Option<Rate>,
        scard_id: Option<ID>,
        ctx: &mut TxContext,
    ) {
        assert!(market.fun_mask & FUNC_MASK_OPEN_POSITION_COMMON_V2 == 0, ERR_FUNCTION_VERSION_EXPIRED);
        assert!(!market.vaults_locked && !market.symbols_locked, ERR_MARKET_ALREADY_LOCKED);
        assert!(open_amount > 0, ERR_INVALID_OPEN_AMOUNT);
        assert!(coin::value(&collateral) > 0, ERR_INVALID_COLLATERAL);
        assert!(coin::value(&fee) > 0, ERR_INVALID_FEE);
        // fee coin type has to be the same as collateral
        assert!(type_name::get<C>() == type_name::get<F>(), ERR_INVALID_FEE_COIN);
        // check package version
        check_version(market);

        let timestamp = clock::timestamp_ms(clock) / 1000;
        // update symbol oi funding if shared funding state is enabled
        let owner = tx_context::sender(ctx);
        let long = parse_direction<D>();

        // Get both sides OI BEFORE mutable borrows for price impact calculation
        let (current_oi_long, current_oi_short) = get_both_sides_oi<L, I>(market);

        let order_min_fee = order_min_fee(market);
        let order_min_collateral_value = order_min_collateral_value(market);
        let symbol_name = SymbolName<I, D> {};
        let symbol: &mut Symbol = bag::borrow_mut(&mut market.symbols, symbol_name);
        let (max_opening_size, max_opening_size_enabled, max_opening_size_per_position, max_opening_size_per_position_enabled) = if (dynamic_object_field::exists_(&market.id, symbol_name)) {
            let config: &SymbolConfig = dynamic_object_field::borrow(&market.id, symbol_name);
            (config.max_opening_size, config.max_opening_size_enabled, config.max_opening_size_per_position, config.max_opening_size_per_position_enabled)
        } else {
            (decimal::zero(), false, decimal::zero(), false)
        };

        let collateral_price_threshold = decimal::from_raw(collateral_price_threshold);
        let symbol_price_config = pool::symbol_price_config(symbol);
        let index_price = get_index_price_v1(&market.id, symbol_price_config, index_feeder, timestamp, false, long);
        let limited_index_price = decimal::from_raw(limited_index_price);
        let index_price_threshold = decimal::from_raw(index_price_threshold);
        let (_, referrer) = get_referral_data(&market.referrals, owner);

        // check max opening size
        if (max_opening_size_enabled && decimal::gt(&max_opening_size, &decimal::zero())) {
            let open_size = agg_price::coins_to_value(
                &index_price,
                open_amount,
            );
            assert!(
                decimal::le(&decimal::add(pool::symbol_opening_size(symbol), open_size), &max_opening_size),
                ERR_EXCEED_MAX_OPENING_SIZE,
            );
        };

        // check max opening size per position
        if (max_opening_size_per_position_enabled && decimal::gt(&max_opening_size_per_position, &decimal::zero())) {
            let open_size = agg_price::coins_to_value(
                &index_price,
                open_amount,
            );
            assert!(
                decimal::le(&open_size, &max_opening_size_per_position),
                ERR_EXCEED_MAX_OPENING_SIZE_PER_POSITION,
            );
        };

        // check if limited order can be placed
        let placed = if (long) {
            decimal::gt(&agg_price::price_of(&index_price), &limited_index_price)
        } else {
            decimal::lt(&agg_price::price_of(&index_price), &limited_index_price)
        };

        if (placed) {
            assert!(trade_level < 2, ERR_CAN_NOT_CREATE_ORDER);
            let vault: &mut Vault<C> = bag::borrow_mut(
                &mut market.vaults,
                VaultName<C> {},
            );

            let collateral_price = agg_price::parse_pyth_feeder_v1_1(
                pool::vault_price_config(vault),
                collateral_feeder,
                timestamp,
            );
            // check order min collateral value
            let collateral_value = agg_price::coins_to_value(&collateral_price, coin::value(&collateral));
            assert!(
                decimal::ge(&collateral_value, &decimal::from_u64(order_min_collateral_value)),
                ERR_ORDER_COLLATERAL_VALUE_INSUFFICIENT
            );
            let fee_balance = coin::into_balance(fee);
            // compute order fee value with collateral price
            let order_fee_value = agg_price::coins_to_value(
                &collateral_price,
                balance::value(&fee_balance),
            );

            assert!(decimal::ge(&order_fee_value, &decimal::div_by_u64(decimal::from_u64(order_min_fee), ORDER_MIN_FEE_MULTIPLIER)), ERR_ORDER_FEE_INSUFFICIENT);

            let order_id = object::new(ctx);
            let order_name = OrderName<C, I, D, F> {
                id: object::uid_to_inner(&order_id),
                owner,
                position_id: option::none(),
            };
            let (order, event) = orders::new_open_position_order_v2(
                timestamp,
                open_amount,
                reserve_amount,
                limited_index_price,
                collateral_price_threshold,
                position_config.inner,
                coin::into_balance(collateral),
                fee_balance,
                scard_id,
                scard_rebate_rate,
                referrer,
            );

            bag::add(&mut market.orders, order_name, order);

            transfer::transfer(
                OrderCap<C, I, D, F> {
                    id: order_id,
                    position_id: order_name.position_id,
                },
                owner,
            );

            // emit order created
            event::emit(OrderCreated { order_name, event });
        } else {
            assert!(trade_level > 0, ERR_CAN_NOT_TRADE_IMMEDIATELY);

            let vault: &mut Vault<C> = bag::borrow_mut(
                &mut market.vaults,
                VaultName<C> {},
            );

            let collateral_price = agg_price::parse_pyth_feeder_v1_1(
                pool::vault_price_config(vault),
                collateral_feeder,
                timestamp,
            );
            // check order min collateral value
            let collateral_value = agg_price::coins_to_value(&collateral_price, coin::value(&collateral));
            assert!(
                decimal::ge(&collateral_value, &decimal::from_u64(order_min_collateral_value)),
                ERR_ORDER_COLLATERAL_VALUE_INSUFFICIENT
            );

            let fee_balance = coin::into_balance(fee);
            let order_fee_value = agg_price::coins_to_value(
                &collateral_price,
                balance::value(&fee_balance),
            );

            assert!(decimal::ge(&order_fee_value, &decimal::div_by_u64(decimal::from_u64(order_min_fee), ORDER_MIN_FEE_MULTIPLIER)), ERR_ORDER_FEE_INSUFFICIENT);

            // Apply price impact for market orders
            let adjusted_index_price = get_execution_price<I>(&market.id, pool::symbol_price_config(symbol), &index_price, current_oi_long, current_oi_short, open_amount, long, long, true);

            let order_id = object::new(ctx);
            let order_internal_id = object::uid_to_inner(&order_id);
            let order_name = OrderName<C, I, D, F> {
                id: order_internal_id,
                owner,
                position_id: option::none(),
            };
            let (order, event) = orders::new_open_market_order(
                timestamp,
                open_amount,
                reserve_amount,
                agg_price::price_of(&adjusted_index_price),
                index_price_threshold,
                collateral_price_threshold,
                position_config.inner,
                coin::into_balance(collateral),
                fee_balance,
                scard_id,
                scard_rebate_rate,
                referrer,
            );

            bag::add(&mut market.orders, order_name, order);

            transfer::transfer(
                OrderCap<C, I, D, F> {
                    id: order_id,
                    position_id: order_name.position_id,
                },
                owner,
            );

            event::emit(OrderCreated { order_name, event });
        }
    }


    // version = 0x1 << 44
    // deprecated
    public entry fun open_position_v2<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        position_config: &WrappedPositionConfig<I, D>,
        collateral_feeder: &PythFeeder,
        index_feeder: &PythFeeder,
        collateral: Coin<C>,
        fee: Coin<F>,
        trade_level: u8, // 0: not, 1: allowed, 2: must
        open_amount: u64,
        reserve_amount: u64,
        collateral_price_threshold: u256,
        limited_index_price: u256,
        ctx: &mut TxContext,
    ) {
        abort(0)
    }

    public entry fun open_position_v2_1<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        position_config: &WrappedPositionConfig<I, D>,
        collateral_feeder: &PythFeederV1,
        index_feeder: &PythFeederV1,
        collateral: Coin<C>,
        fee: Coin<F>,
        trade_level: u8, // 0: not, 1: allowed, 2: must
        open_amount: u64,
        reserve_amount: u64,
        collateral_price_threshold: u256,
        limited_index_price: u256,
        ctx: &mut TxContext,
    ) {
        // disabled
        abort(0)
    }

    // open position v3 uses market order pattern
    public entry fun open_position_v3<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        position_config: &WrappedPositionConfig<I, D>,
        collateral_feeder: &PythFeederV1,
        index_feeder: &PythFeederV1,
        collateral: Coin<C>,
        fee: Coin<F>,
        trade_level: u8, // 0: not, 1: allowed, 2: must
        open_amount: u64,
        reserve_amount: u64,
        collateral_price_threshold: u256,
        limited_index_price: u256,
        index_price_threshold: u256, // index price threshold is the maximum allowed price difference between the current index price and the order index price
        ctx: &mut TxContext,
    ) {
        assert!(market.fun_mask & FUNC_MASK_OPEN_POSITION_V3 == 0, ERR_FUNCTION_VERSION_EXPIRED);
        assert!(!market.vaults_locked && !market.symbols_locked, ERR_MARKET_ALREADY_LOCKED);

        open_position_common_v2(
            clock,
            market, 
            position_config,
            collateral_feeder,
            index_feeder,
            collateral,
            fee,
            trade_level,
            open_amount,
            reserve_amount,
            collateral_price_threshold,
            limited_index_price,
            index_price_threshold,
            option::none(), // no scard rebate
            option::none(), // no scard id
            ctx
        )
    }

    // version = 0x1 << 45
    // deprecated
    public entry fun open_position_with_scard<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        position_config: &WrappedPositionConfig<I, D>,
        collateral_feeder: &PythFeeder,
        index_feeder: &PythFeeder,
        collateral: Coin<C>,
        fee: Coin<F>,
        trade_level: u8, // 0: not, 1: allowed, 2: must
        open_amount: u64,
        reserve_amount: u64,
        collateral_price_threshold: u256,
        limited_index_price: u256,
        sudo_card: &SudoCard,
        ctx: &mut TxContext,
    ) {
        abort(0)
    }

    public entry fun open_position_with_scard_v1<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        position_config: &WrappedPositionConfig<I, D>,
        collateral_feeder: &PythFeederV1,
        index_feeder: &PythFeederV1,
        collateral: Coin<C>,
        fee: Coin<F>,
        trade_level: u8, // 0: not, 1: allowed, 2: must
        open_amount: u64,
        reserve_amount: u64,
        collateral_price_threshold: u256,
        limited_index_price: u256,
        sudo_card: &SudoCard,
        ctx: &mut TxContext,
    ) {
        // disabled
        abort(0)
    }

    // open position with scard v2 uses market order pattern
    public entry fun open_position_with_scard_v2<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        position_config: &WrappedPositionConfig<I, D>,
        collateral_feeder: &PythFeederV1,
        index_feeder: &PythFeederV1,
        collateral: Coin<C>,
        fee: Coin<F>,
        trade_level: u8, // 0: not, 1: allowed, 2: must
        open_amount: u64,
        reserve_amount: u64,
        collateral_price_threshold: u256,
        limited_index_price: u256,
        index_price_threshold: u256,
        sudo_card: &SudoCard,
        ctx: &mut TxContext,
    ) {
        assert!(market.fun_mask & FUNC_MASK_OPEN_POSITION_WITH_SCARD_V2 == 0, ERR_FUNCTION_VERSION_EXPIRED);
        assert!(!market.vaults_locked && !market.symbols_locked, ERR_MARKET_ALREADY_LOCKED);
        assert!(open_amount > 0, ERR_INVALID_OPEN_AMOUNT);
        assert!(coin::value(&collateral) > 0, ERR_INVALID_COLLATERAL);
        assert!(coin::value(&fee) > 0, ERR_INVALID_FEE);

        let scard_rebate_rate = calculate_card_rebate_rate(sudo_card);
        open_position_common_v2(
            clock,
            market, 
            position_config,
            collateral_feeder,
            index_feeder,
            collateral,
            fee,
            trade_level,
            open_amount,
            reserve_amount,
            collateral_price_threshold,
            limited_index_price,
            index_price_threshold,
            option::some(scard_rebate_rate),
            option::some(object::id(sudo_card)),
            ctx
        )
    }

    // decrease position common v2 supports market order
    #[lint_allow(self_transfer)]
    #[allow(unused_mut_ref)] 
    fun decrease_position_common_v2<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        position_cap: &PositionCap<C, I, D>,
        collateral_feeder: &PythFeederV1,
        index_feeder: &PythFeederV1,
        fee: Coin<F>,
        trade_level: u8, // 0: not, 1: allowed, 2: must
        take_profit: bool,
        decrease_amount: u64,
        collateral_price_threshold: u256,
        limited_index_price: u256,
        index_price_threshold: u256,
        scard_rebate_rate: Option<Rate>,
        scard_id: Option<ID>,
        ctx: &mut TxContext,
    ) {
        assert!(market.fun_mask & FUNC_MASK_DECREASE_POSITION_COMMON_V2 == 0, ERR_FUNCTION_VERSION_EXPIRED);
        assert!(!market.vaults_locked && !market.symbols_locked, ERR_MARKET_ALREADY_LOCKED);
        assert!(decrease_amount > 0, ERR_INVALID_DECREASE_AMOUNT);
        assert!(coin::value(&fee) > 0, ERR_INVALID_FEE);
        assert!(type_name::get<C>() == type_name::get<F>(), ERR_INVALID_FEE_COIN);
        // check package version
        check_version(market);

        let timestamp = clock::timestamp_ms(clock) / 1000;

        let owner = tx_context::sender(ctx);
        let long = parse_direction<D>();

        // Get both sides OI BEFORE mutable borrows for price impact calculation
        let (current_oi_long, current_oi_short) = get_both_sides_oi<L, I>(market);

        let order_min_fee = order_min_fee(market);
        let symbol: &mut Symbol = bag::borrow_mut(&mut market.symbols, SymbolName<I, D> {});
        let position_name = PositionName<C, I, D> {
            id: object::uid_to_inner(&position_cap.id),
            owner,
        };

        let collateral_price_threshold = decimal::from_raw(collateral_price_threshold);
        let symbol_price_config = pool::symbol_price_config(symbol);
        let index_price = get_index_price_v1(&market.id, symbol_price_config, index_feeder, timestamp, false, long);
        let limited_index_price = decimal::from_raw(limited_index_price);
        let index_price_threshold = decimal::from_raw(index_price_threshold);
        let (_, referrer) = get_referral_data(&market.referrals, owner);

        // check if limit order can be placed
        let placed = if (long) {
            decimal::lt(&agg_price::price_of(&index_price), &limited_index_price)
        } else {
            decimal::gt(&agg_price::price_of(&index_price), &limited_index_price)
        };

        // Decrease order is allowed to create:
        // 1: limit order can be placed
        // 2: limit order can be placed, but it must be a stop loss order
        if (placed || !take_profit) {
            assert!(trade_level < 2, ERR_CAN_NOT_CREATE_ORDER);
            let vault: &mut Vault<C> = bag::borrow_mut(
                &mut market.vaults,
                VaultName<C> {},
            );
            let collateral_price = agg_price::parse_pyth_feeder_v1_1(
                pool::vault_price_config(vault),
                collateral_feeder,
                timestamp,
            );
            let fee_balance = coin::into_balance(fee);
            // compute order fee value with collateral price
            let order_fee_value = agg_price::coins_to_value(
                &collateral_price,
                balance::value(&fee_balance),
            );
            // Need to access the position to get its config
            let position: &mut Position<C> = bag::borrow_mut(
                &mut market.positions,
                position_name,
            );

            assert!(decimal::ge(&order_fee_value, &decimal::div_by_u64(decimal::from_u64(order_min_fee), ORDER_MIN_FEE_MULTIPLIER)), ERR_ORDER_FEE_INSUFFICIENT);

            let order_id = object::new(ctx);
            let order_name = OrderName<C, I, D, F> {
                id: object::uid_to_inner(&order_id),
                owner,
                position_id: option::some(position_name.id),
            };
            let (order, event) = orders::new_decrease_position_order_v2<F>(
                timestamp,
                take_profit,
                decrease_amount,
                limited_index_price,
                collateral_price_threshold,
                fee_balance,
                scard_id,
                scard_rebate_rate,
                referrer,
            );

            bag::add(&mut market.orders, order_name, order);

            transfer::transfer(
                OrderCap<C, I, D, F> {
                    id: order_id,
                    position_id: order_name.position_id,
                },
                owner,
            );

            // emit order created
            event::emit(OrderCreated { order_name, event });
        } else {
            assert!(trade_level > 0, ERR_CAN_NOT_TRADE_IMMEDIATELY);

            let vault: &mut Vault<C> = bag::borrow_mut(
                &mut market.vaults,
                VaultName<C> {},
            );
            let collateral_price = agg_price::parse_pyth_feeder_v1_1(
                pool::vault_price_config(vault),
                collateral_feeder,
                timestamp,
            );
            let fee_balance = coin::into_balance(fee);
            // compute order fee value with collateral price
            let order_fee_value = agg_price::coins_to_value(
                &collateral_price,
                balance::value(&fee_balance),
            );
            // Need to access the position to get its config
            let position: &mut Position<C> = bag::borrow_mut(
                &mut market.positions,
                position_name,
            );

            assert!(decimal::ge(&order_fee_value, &decimal::div_by_u64(decimal::from_u64(order_min_fee), ORDER_MIN_FEE_MULTIPLIER)), ERR_ORDER_FEE_INSUFFICIENT);

            // Apply price impact for market orders (closing position)
            let adjusted_index_price = get_execution_price<I>(&market.id, pool::symbol_price_config(symbol), &index_price, current_oi_long, current_oi_short, decrease_amount, long, long, false);

            let order_id = object::new(ctx);
            let order_name = OrderName<C, I, D, F> {
                id: object::uid_to_inner(&order_id),
                owner,
                position_id: option::some(position_name.id),
            };
            // market order creation
            let (order, event) = orders::new_decrease_market_order<F>(
                timestamp,
                take_profit,
                decrease_amount,
                agg_price::price_of(&adjusted_index_price),
                index_price_threshold,
                collateral_price_threshold,
                fee_balance,
                scard_id,
                scard_rebate_rate,
                referrer,
            );

            bag::add(&mut market.orders, order_name, order);

            transfer::transfer(
                OrderCap<C, I, D, F> {
                    id: order_id,
                    position_id: order_name.position_id,
                },
                owner,
            );

            // emit order created
            event::emit(OrderCreated { order_name, event });
        }
    }

    fun update_symbol_oi_funding<L, I>(
        market: &mut Market<L>,
        timestamp: u64,
    ) : bool {
        let state_key = funding::new_funding_state_key<I>();
        if (dynamic_object_field::exists_(&market.id, state_key)) {
            // Read max OI caps before taking a mutable borrow of state — both
            // use market.id so we must not overlap the borrows.
            // Prefer PriceImpactConfig values; fall back to SymbolConfig.max_opening_size.
            let config_key = price_impact::new_config_key<I>();
            let (raw_max_oi_long, raw_max_oi_short) = if (dynamic_object_field::exists_(&market.id, config_key)) {
                let config: &PriceImpactConfig = dynamic_object_field::borrow(&market.id, config_key);
                (price_impact::max_oi_long(config), price_impact::max_oi_short(config))
            } else {
                (decimal::zero(), decimal::zero())
            };
            let max_oi_long = if (decimal::is_zero(&raw_max_oi_long)) {
                let sym_name = SymbolName<I, LONG> {};
                if (dynamic_object_field::exists_(&market.id, sym_name)) {
                    let sc: &SymbolConfig = dynamic_object_field::borrow(&market.id, sym_name);
                    sc.max_opening_size
                } else { decimal::zero() }
            } else { raw_max_oi_long };
            let max_oi_short = if (decimal::is_zero(&raw_max_oi_short)) {
                let sym_name = SymbolName<I, SHORT> {};
                if (dynamic_object_field::exists_(&market.id, sym_name)) {
                    let sc: &SymbolConfig = dynamic_object_field::borrow(&market.id, sym_name);
                    sc.max_opening_size
                } else { decimal::zero() }
            } else { raw_max_oi_short };

            let state: &mut FundingState = dynamic_object_field::borrow_mut(&mut market.id, state_key);
            if (funding::is_enabled(state)) {
                let long_symbol_name = SymbolName<I, LONG> {};
                let short_symbol_name = SymbolName<I, SHORT> {};
                let (long_size, long_acc_funding_rate, long_unrealised_funding, _long_last_update) = {
                    let s: &Symbol = bag::borrow(&market.symbols, long_symbol_name);
                    (
                        pool::symbol_opening_size(s),
                        pool::symbol_acc_funding_rate(s, srate::zero()),
                        pool::symbol_unrealised_funding_fee_value(s, srate::zero()),
                        pool::symbol_last_update(s),
                    )
                };
                let (short_size, short_acc_funding_rate, short_unrealised_funding, _short_last_update) = {
                    let s: &Symbol = bag::borrow(&market.symbols, short_symbol_name);
                    (
                        pool::symbol_opening_size(s),
                        pool::symbol_acc_funding_rate(s, srate::zero()),
                        pool::symbol_unrealised_funding_fee_value(s, srate::zero()),
                        pool::symbol_last_update(s),
                    )
                };
                let result = funding::compute_oi_funding(
                    long_size,
                    long_acc_funding_rate,
                    long_unrealised_funding,
                    short_size,
                    short_acc_funding_rate,
                    short_unrealised_funding,
                    max_oi_long,
                    max_oi_short,
                    state,
                    timestamp,
                );
                let long_symbol: &mut Symbol = bag::borrow_mut(&mut market.symbols, long_symbol_name);
                funding::refresh_symbol_oi_funding(result, long_symbol, true);
                let short_symbol: &mut Symbol = bag::borrow_mut(&mut market.symbols, short_symbol_name);
                funding::refresh_symbol_oi_funding(result, short_symbol, false);
                funding::set_funding_state_last_update(state, timestamp);
                return true
            } else {
                // Advance last_update while disabled to avoid incorrect accrual
                // this allows us to switch back to original funding calculation
                funding::set_funding_state_last_update(state, timestamp);
            };
        };
        false
    }

    // version = 0x1 << 47
    // deprecated
    public entry fun decrease_position_v2<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        position_cap: &PositionCap<C, I, D>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_feeder: &PythFeeder,
        index_feeder: &PythFeeder,
        fee: Coin<F>,
        trade_level: u8, // 0: not, 1: allowed, 2: must
        take_profit: bool,
        decrease_amount: u64,
        collateral_price_threshold: u256,
        limited_index_price: u256,
        ctx: &mut TxContext,
    ) {
        abort(0)
    }

    public entry fun decrease_position_v2_1<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        position_cap: &PositionCap<C, I, D>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_feeder: &PythFeederV1,
        index_feeder: &PythFeederV1,
        fee: Coin<F>,
        trade_level: u8, // 0: not, 1: allowed, 2: must
        take_profit: bool,
        decrease_amount: u64,
        collateral_price_threshold: u256,
        limited_index_price: u256,
        ctx: &mut TxContext,
    ) {
        // disabled
        abort(0)
    }

    // decrease position v3 uses market order pattern
    public entry fun decrease_position_v3<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        position_cap: &PositionCap<C, I, D>,
        collateral_feeder: &PythFeederV1,
        index_feeder: &PythFeederV1,
        fee: Coin<F>,
        trade_level: u8, // 0: not, 1: allowed, 2: must
        take_profit: bool,
        decrease_amount: u64,
        collateral_price_threshold: u256,
        limited_index_price: u256,
        index_price_threshold: u256,
        ctx: &mut TxContext,
    ) {
        assert!(market.fun_mask & FUNC_MASK_DECREASE_POSITION_V3 == 0, ERR_FUNCTION_VERSION_EXPIRED);
        assert!(!market.vaults_locked && !market.symbols_locked, ERR_MARKET_ALREADY_LOCKED);
        check_version(market);

        decrease_position_common_v2(
            clock,
            market,
            position_cap,
            collateral_feeder,
            index_feeder,
            fee,
            trade_level,
            take_profit,
            decrease_amount,
            collateral_price_threshold,
            limited_index_price,
            index_price_threshold,
            option::none(), // no scard rebate
            option::none(), // no scard id
            ctx
        )
    }

    // version = 0x1 << 48
    // deprecated
    public entry fun decrease_position_with_scard<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        position_cap: &PositionCap<C, I, D>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_feeder: &PythFeeder,
        index_feeder: &PythFeeder,
        fee: Coin<F>,
        trade_level: u8,
        take_profit: bool,
        decrease_amount: u64,
        collateral_price_threshold: u256,
        limited_index_price: u256,
        sudo_card: &SudoCard,
        ctx: &mut TxContext,
    ) {
        abort(0)
    }

    public entry fun decrease_position_with_scard_v1<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        position_cap: &PositionCap<C, I, D>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_feeder: &PythFeederV1,
        index_feeder: &PythFeederV1,
        fee: Coin<F>,
        trade_level: u8,
        take_profit: bool,
        decrease_amount: u64,
        collateral_price_threshold: u256,
        limited_index_price: u256,
        sudo_card: &SudoCard,
        ctx: &mut TxContext,
    ) {
        // disabled
        abort(0)
    }

    // decrease position with scard v2 uses market order pattern
    public entry fun decrease_position_with_scard_v2<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        position_cap: &PositionCap<C, I, D>,
        collateral_feeder: &PythFeederV1,
        index_feeder: &PythFeederV1,
        fee: Coin<F>,
        trade_level: u8,
        take_profit: bool,
        decrease_amount: u64,
        collateral_price_threshold: u256,
        limited_index_price: u256,
        index_price_threshold: u256,
        sudo_card: &SudoCard,
        ctx: &mut TxContext,
    ) {
        assert!(market.fun_mask & FUNC_MASK_DECREASE_POSITION_WITH_SCARD_V2 == 0, ERR_FUNCTION_VERSION_EXPIRED);
        assert!(!market.vaults_locked && !market.symbols_locked, ERR_MARKET_ALREADY_LOCKED);
        assert!(decrease_amount > 0, ERR_INVALID_DECREASE_AMOUNT);
        assert!(coin::value(&fee) > 0, ERR_INVALID_FEE);

        let scard_rebate_rate = calculate_card_rebate_rate(sudo_card);
        decrease_position_common_v2(
            clock,
            market,
            position_cap,
            collateral_feeder,
            index_feeder,
            fee,
            trade_level,
            take_profit,
            decrease_amount,
            collateral_price_threshold,
            limited_index_price,
            index_price_threshold,
            option::some(scard_rebate_rate), // scard rebate rate
            option::some(object::id(sudo_card)), // scard id
            ctx
        )
    }

    // Order V2 Methods
    // deprecated
    public entry fun execute_open_position_order_v2<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_feeder: &PythFeeder,
        index_feeder: &PythFeeder,
        owner: address,
        order_id: address,
        ctx: &mut TxContext,
    ) {
        abort(0)
    }

    // deprecated
    public entry fun execute_decrease_position_order_v2<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_feeder: &PythFeeder,
        index_feeder: &PythFeeder,
        owner: address,
        order_id: address,
        position_id: address,
        ctx: &mut TxContext,
    ) {
        abort(0)
    }

    // deprecated
    public entry fun execute_open_position_order_v2_1<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_feeder: &PythFeederV1,
        index_feeder: &PythFeederV1,
        owner: address,
        order_id: address,
        ctx: &mut TxContext,
    ) {
        abort(0)
    }

    // deprecated
    public entry fun execute_decrease_position_order_v2_1<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_feeder: &PythFeederV1,
        index_feeder: &PythFeederV1,
        owner: address,
        order_id: address,
        position_id: address,
        ctx: &mut TxContext,
    ) {
        abort(0)
    }

    // deprecated
    public entry fun execute_open_market_order<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_feeder: &PythFeederV1,
        index_feeder: &PythFeederV1,
        owner: address,
        order_id: address,
        ctx: &mut TxContext,
    ) {
        abort(0)
    }
    
    // deprecated
    public entry fun execute_decrease_market_order<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_feeder: &PythFeederV1,
        index_feeder: &PythFeederV1,
        owner: address,
        order_id: address,
        position_id: address,
        ctx: &mut TxContext,
    ) {
        abort(0)
    }

    public entry fun clear_open_position_order_v2<L, C, I, D, F>(
        market: &mut Market<L>,
        order_cap: OrderCap<C, I, D, F>,
        ctx: &mut TxContext,
    ) {
        abort(0)
    }

    public entry fun clear_decrease_position_order_v2<L, C, I, D, F>(
        market: &mut Market<L>,
        order_cap: OrderCap<C, I, D, F>,
        ctx: &mut TxContext,
    ) {
        abort(0)
    }

    public entry fun clear_open_market_order<L, C, I, D, F>(
        market: &mut Market<L>,
        order_cap: OrderCap<C, I, D, F>,
        ctx: &mut TxContext,
    ) {
        // deprecated: use clear_open_position_order_unified
        abort(0)
    }

    public entry fun clear_decrease_market_order<L, C, I, D, F>(
        market: &mut Market<L>,
        order_cap: OrderCap<C, I, D, F>,
        ctx: &mut TxContext,
    ) {
        // deprecated: use clear_decrease_position_order_unified
        abort(0)
    }

    public entry fun clear_open_position_order_unified<L, C, I, D, F>(
        market: &mut Market<L>,
        order_cap: OrderCap<C, I, D, F>,
        ctx: &mut TxContext,
    ) {
        assert!(market.fun_mask & FUNC_MASK_CLEAR_OPEN_POSITION_ORDER_UNIFIED == 0, ERR_FUNCTION_VERSION_EXPIRED);
        // check package version
        check_version(market);

        let owner = tx_context::sender(ctx);

        let OrderCap { id, position_id } = order_cap;

        let order_name = OrderName<C, I, D, F> {
            id: object::uid_to_inner(&id),
            owner,
            position_id,
        };

        // match with order type
        let (collateral, fee) = if (bag::contains_with_type<OrderName<C, I, D, F>, OpenPositionOrderV2<C, F>>(&market.orders, order_name)) {
            let order_v2: OpenPositionOrderV2<C, F> =
                bag::remove(&mut market.orders, order_name);
            orders::destroy_open_position_order_v2(order_v2)
        } else if (bag::contains_with_type<OrderName<C, I, D, F>, OpenMarketOrder<C, F>>(&market.orders, order_name)) {
            let order: OpenMarketOrder<C, F> =
                bag::remove(&mut market.orders, order_name);
            orders::destroy_open_market_order(order)
        } else {
            (balance::zero(), balance::zero())
        };

        object::delete(id);

        // emit order cleared
        event::emit(OrderCleared { order_name });

        pay_from_balance(collateral, owner, ctx);
        pay_from_balance(fee, owner, ctx);
    }

    public entry fun clear_decrease_position_order_unified<L, C, I, D, F>(
        market: &mut Market<L>,
        order_cap: OrderCap<C, I, D, F>,
        ctx: &mut TxContext,
    ) {
        assert!(market.fun_mask & FUNC_MASK_CLEAR_DECREASE_POSITION_ORDER_UNIFIED == 0, ERR_FUNCTION_VERSION_EXPIRED);
        // check package version
        check_version(market);

        let owner = tx_context::sender(ctx);

        let OrderCap { id, position_id } = order_cap;

        let order_name = OrderName<C, I, D, F> {
            id: object::uid_to_inner(&id),
            owner,
            position_id,
        };
        let fee = if (bag::contains_with_type<OrderName<C, I, D, F>, DecreasePositionOrderV2<F>>(&market.orders, order_name)) {
            let order_v2: DecreasePositionOrderV2<F> =
                bag::remove(&mut market.orders, order_name);
            orders::destroy_decrease_position_order_v2(order_v2)
        } else if (bag::contains_with_type<OrderName<C, I, D, F>, DecreaseMarketOrder<F>>(&market.orders, order_name)) {
            let order: DecreaseMarketOrder<F> =
                bag::remove(&mut market.orders, order_name);
            orders::destroy_decrease_market_order(order)
        } else {
            balance::zero()
        };

        object::delete(id);

        // emit order cleared
        event::emit(OrderCleared { order_name });

        pay_from_balance(fee, owner, ctx);
    }

    // === v3 functions using zo-oracle ===

    // deprecated: use execute_open_position_order_v3_1
    #[allow(unused_variable, unused_type_parameter)]
    public entry fun execute_open_position_order_v3<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        oracle_registry: &OracleRegistry,
        collateral_feeder: &PythFeederV1,
        index_feeder: &PythFeederV1,
        stork_state: &StorkState,
        owner: address,
        order_id: address,
        ctx: &mut TxContext,
    ) {
        abort(0)
    }

    // deprecated: use execute_open_market_order_v3_1
    #[allow(unused_variable, unused_type_parameter)]
    public entry fun execute_open_market_order_v2<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        oracle_registry: &OracleRegistry,
        collateral_feeder: &PythFeederV1,
        index_feeder: &PythFeederV1,
        stork_state: &StorkState,
        owner: address,
        order_id: address,
        ctx: &mut TxContext,
    ) {
        abort(0)
    }

    // deprecated: use execute_decrease_market_order_v3_1
    #[allow(unused_variable, unused_type_parameter)]
    public entry fun execute_decrease_market_order_v2<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        oracle_registry: &OracleRegistry,
        collateral_feeder: &PythFeederV1,
        index_feeder: &PythFeederV1,
        stork_state: &StorkState,
        owner: address,
        order_id: address,
        position_id: address,
        ctx: &mut TxContext,
    ) {
        abort(0)
    }

    // deprecated: use execute_decrease_position_order_v3_1
    #[allow(unused_variable, unused_type_parameter)]
    public entry fun execute_decrease_position_order_v3<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        oracle_registry: &OracleRegistry,
        collateral_feeder: &PythFeederV1,
        index_feeder: &PythFeederV1,
        stork_state: &StorkState,
        owner: address,
        order_id: address,
        position_id: address,
        ctx: &mut TxContext,
    ) {
        abort(0)
    }

    // === v3_1 functions using Pyth Pro (Lazer) ===

    /// Liquidate position using Pyth Pro (Lazer) for index and collateral prices.
    /// Because `PythProUpdateV2` is a non-key struct passed from a PTB call result, this is
    /// declared `public fun` rather than `public entry fun`.
    public fun liquidate_position_v3_1<L, C, I, D>(
        clock: &Clock,
        market: &mut Market<L>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        oracle_registry: &OracleRegistry,
        stork_state: &StorkState,
        pyth_pro_update: &PythProUpdateV2,
        owner: address,
        position_id: address,
        ctx: &mut TxContext,
    ) {
        assert!(market.fun_mask & FUNC_MASK_LIQUIDATE_POSITION_V3_1 == 0, ERR_FUNCTION_VERSION_EXPIRED);
        assert!(!market.vaults_locked && !market.symbols_locked, ERR_MARKET_ALREADY_LOCKED);
        check_version(market);

        let timestamp = clock::timestamp_ms(clock) / 1000;
        let oi_funding_enabled = update_symbol_oi_funding<L, I>(market, timestamp);

        let liquidator = tx_context::sender(ctx);
        let lp_supply_amount = lp_supply_amount(market);
        let long = parse_direction<D>();

        let vault: &mut Vault<C> = bag::borrow_mut(
            &mut market.vaults,
            VaultName<C> {},
        );
        let symbol: &mut Symbol = bag::borrow_mut(
            &mut market.symbols,
            SymbolName<I, D> {},
        );

        let position_name = PositionName<C, I, D> {
            id: object::id_from_address(position_id),
            owner,
        };
        let position: &mut Position<C> = bag::borrow_mut(
            &mut market.positions,
            position_name,
        );

        let vault_price_config = pool::vault_price_config(vault);
        let collateral_max_staleness_ms = (agg_price::max_interval_of(vault_price_config) as u64) * 1000;
        let normalized_collateral_price = oracle_adapter::get_validated_pyth_pro_price_v2<C>(
            oracle_registry,
            pyth_pro_update,
            stork_state,
            clock,
            collateral_max_staleness_ms,
        );
        let collateral_price = agg_price::from_normalized_price(
            vault_price_config,
            &normalized_collateral_price,
        );

        let symbol_price_config = pool::symbol_price_config(symbol);
        let index_max_staleness_ms = (agg_price::max_interval_of(symbol_price_config) as u64) * 1000;
        let normalized_index_price = oracle_adapter::get_validated_pyth_pro_price_v2<I>(
            oracle_registry,
            pyth_pro_update,
            stork_state,
            clock,
            index_max_staleness_ms,
        );
        let index_price = agg_price::from_normalized_price(
            symbol_price_config,
            &normalized_index_price,
        );

        let (liquidation_fee_rate, fee_collector) = if (dynamic_object_field::exists_(&market.id, LIQUIDATION_FEE_CONFIG_DYNAMIC_KEY)) {
            let liq_fee_config: &LiquidationFeeConfig = dynamic_object_field::borrow(
                &market.id,
                LIQUIDATION_FEE_CONFIG_DYNAMIC_KEY,
            );
            (fee::get_liquidation_fee_rate(liq_fee_config), fee::get_liquidation_fee_collector(liq_fee_config))
        } else {
            (rate::zero(), @0x0)
        };

        let vault_name = LossProtectionVaultName<C> {};
        let (liquidation_bonus, to_fee_collector, event) = if (dynamic_object_field::exists_(&market.id, vault_name)) {
            let config: &LossProtectionVaultConfig<C> = dynamic_object_field::borrow(&market.id, vault_name);
            if (config.enabled) {
                let config: &mut LossProtectionVaultConfig<C> = dynamic_object_field::borrow_mut(&mut market.id, vault_name);
                pool::liquidate_position_v1_2_with_loss_protection(
                    vault,
                    symbol,
                    position,
                    reserving_fee_model,
                    funding_fee_model,
                    &collateral_price,
                    &index_price,
                    long,
                    lp_supply_amount,
                    timestamp,
                    liquidator,
                    oi_funding_enabled,
                    &mut config.vault,
                    config.liquidation_percentage,
                    liquidation_fee_rate,
                    fee_collector,
                )
            } else {
                pool::liquidate_position_v1_2(
                    vault,
                    symbol,
                    position,
                    reserving_fee_model,
                    funding_fee_model,
                    &collateral_price,
                    &index_price,
                    long,
                    lp_supply_amount,
                    timestamp,
                    liquidator,
                    oi_funding_enabled,
                    liquidation_fee_rate,
                    fee_collector,
                )
            }
        } else {
            pool::liquidate_position_v1_2(
                vault,
                symbol,
                position,
                reserving_fee_model,
                funding_fee_model,
                &collateral_price,
                &index_price,
                long,
                lp_supply_amount,
                timestamp,
                liquidator,
                oi_funding_enabled,
                liquidation_fee_rate,
                fee_collector,
            )
        };

        pay_from_balance(liquidation_bonus, liquidator, ctx);
        pay_from_balance(to_fee_collector, fee_collector, ctx);

        event::emit(PositionClaimed {
            position_name: option::some(position_name),
            event,
        });
    }

    /// Execute open position order using Pyth Pro (Lazer) for index and collateral prices.
    /// Because `PythProUpdateV2` is a non-key struct passed from a PTB call result, this is
    /// declared `public fun` rather than `public entry fun`.
    public fun execute_open_position_order_v3_1<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        oracle_registry: &OracleRegistry,
        stork_state: &StorkState,
        pyth_pro_update: &PythProUpdateV2,
        owner: address,
        order_id: address,
        ctx: &mut TxContext,
    ) {
        assert!(market.fun_mask & FUNC_MASK_EXECUTE_OPEN_POSITION_ORDER_V3_1 == 0, ERR_FUNCTION_VERSION_EXPIRED);
        assert!(!market.vaults_locked && !market.symbols_locked, ERR_MARKET_ALREADY_LOCKED);
        check_version(market);

        let timestamp = clock::timestamp_ms(clock) / 1000;
        let oi_funding_enabled = update_symbol_oi_funding<L, I>(market, timestamp);
        let executor = tx_context::sender(ctx);
        let lp_supply_amount = lp_supply_amount(market);
        let long = parse_direction<D>();

        let (current_oi_long, current_oi_short) = get_both_sides_oi<L, I>(market);

        let order_name = OrderName<C, I, D, F> {
            id: object::id_from_address(order_id),
            owner,
            position_id: option::none(),
        };
        let order_ref: &OpenPositionOrderV2<C, F> = bag::borrow(&market.orders, order_name);
        let open_amount = orders::get_open_amount(order_ref);

        let order: &mut OpenPositionOrderV2<C, F> = bag::borrow_mut(
            &mut market.orders,
            order_name,
        );

        let vault: &mut Vault<C> = bag::borrow_mut(
            &mut market.vaults,
            VaultName<C> {},
        );
        let symbol: &mut Symbol = bag::borrow_mut(
            &mut market.symbols,
            SymbolName<I, D> {},
        );

        let vault_price_config = pool::vault_price_config(vault);
        let collateral_max_staleness_ms = (agg_price::max_interval_of(vault_price_config) as u64) * 1000;
        let normalized_collateral_price = oracle_adapter::get_validated_pyth_pro_price_v2<C>(
            oracle_registry,
            pyth_pro_update,
            stork_state,
            clock,
            collateral_max_staleness_ms,
        );
        let collateral_price = agg_price::from_normalized_price(
            vault_price_config,
            &normalized_collateral_price,
        );

        let symbol_price_config = pool::symbol_price_config(symbol);
        let index_price = get_index_price_pyth_pro<I>(
            &market.id,
            symbol_price_config,
            pyth_pro_update,
            oracle_registry,
            stork_state,
            clock,
            !long,
        );
        let execution_price = get_execution_price<I>(
            &market.id,
            symbol_price_config,
            &index_price,
            current_oi_long,
            current_oi_short,
            open_amount,
            long,
            long,
            true,
        );

        let fee_config: &FeeConfig = dynamic_object_field::borrow(&market.id, FEE_CONFIG_DYNAMIC_KEY);
        let (referral_rate, referrer) = get_referral_data(&market.referrals, owner);
        let (result, fee) = orders::execute_open_position_order_v2_2(
            order,
            vault,
            symbol,
            fee_config,
            reserving_fee_model,
            funding_fee_model,
            &collateral_price,
            &index_price,
            &execution_price,
            referral_rate,
            long,
            lp_supply_amount,
            timestamp,
            oi_funding_enabled,
        );

        let (position, referral_rebate, fee_rebate, scard_fee_rebate, event) =
            pool::unwrap_open_position_result_v2(result);

        let position_id = object::new(ctx);
        let position_name = PositionName<C, I, D> {
            id: object::uid_to_inner(&position_id),
            owner,
        };

        bag::add(&mut market.positions, position_name, position);

        transfer::transfer(
            PositionCap<C, I, D> { id: position_id },
            owner,
        );

        let fee_collector = fee::get_fee_collector(fee_config);
        pay_from_balance(referral_rebate, referrer, ctx);
        pay_from_balance(fee_rebate, fee_collector, ctx);

        if (balance::value(&scard_fee_rebate) > 0) {
            if (option::is_some(orders::get_scard_id_from_open_order_v2(order))) {
                let scard_id = *option::borrow(orders::get_scard_id_from_open_order_v2(order));
                pay_from_balance(scard_fee_rebate, object::id_to_address(&scard_id), ctx);
            } else {
                pay_from_balance(scard_fee_rebate, fee_collector, ctx);
            };
        } else {
            pay_from_balance(scard_fee_rebate, fee_collector, ctx);
        };

        event::emit(OrderExecuted {
            executor,
            order_name,
            claim: PositionClaimed {
                position_name: option::some(position_name),
                event,
            },
        });
        pay_from_balance(fee, executor, ctx);
    }

    /// Execute open market order using Pyth Pro (Lazer) for index and collateral prices.
    /// Because `PythProUpdateV2` is a non-key struct passed from a PTB call result, this is
    /// declared `public fun` rather than `public entry fun`.
    public fun execute_open_market_order_v3_1<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        oracle_registry: &OracleRegistry,
        stork_state: &StorkState,
        pyth_pro_update: &PythProUpdateV2,
        owner: address,
        order_id: address,
        ctx: &mut TxContext,
    ) {
        assert!(market.fun_mask & FUNC_MASK_EXECUTE_OPEN_MARKET_ORDER_V3_1 == 0, ERR_FUNCTION_VERSION_EXPIRED);
        assert!(!market.vaults_locked && !market.symbols_locked, ERR_MARKET_ALREADY_LOCKED);
        check_version(market);

        let timestamp = clock::timestamp_ms(clock) / 1000;
        let oi_funding_enabled = update_symbol_oi_funding<L, I>(market, timestamp);
        let executor = tx_context::sender(ctx);
        let lp_supply_amount = lp_supply_amount(market);
        let long = parse_direction<D>();

        let (current_oi_long, current_oi_short) = get_both_sides_oi<L, I>(market);

        let order_name = OrderName<C, I, D, F> {
            id: object::id_from_address(order_id),
            owner,
            position_id: option::none(),
        };
        let order_ref: &OpenMarketOrder<C, F> = bag::borrow(&market.orders, order_name);
        let open_amount = orders::get_open_amount_market_order(order_ref);

        let order: &mut OpenMarketOrder<C, F> = bag::borrow_mut(&mut market.orders, order_name);

        let vault: &mut Vault<C> = bag::borrow_mut(
            &mut market.vaults,
            VaultName<C> {},
        );
        let symbol: &mut Symbol = bag::borrow_mut(
            &mut market.symbols,
            SymbolName<I, D> {},
        );

        let vault_price_config = pool::vault_price_config(vault);
        let collateral_max_staleness_ms = (agg_price::max_interval_of(vault_price_config) as u64) * 1000;
        let normalized_collateral_price = oracle_adapter::get_validated_pyth_pro_price_v2<C>(
            oracle_registry,
            pyth_pro_update,
            stork_state,
            clock,
            collateral_max_staleness_ms,
        );
        let collateral_price = agg_price::from_normalized_price(
            vault_price_config,
            &normalized_collateral_price,
        );

        let symbol_price_config = pool::symbol_price_config(symbol);
        let index_price = get_index_price_pyth_pro<I>(
            &market.id,
            symbol_price_config,
            pyth_pro_update,
            oracle_registry,
            stork_state,
            clock,
            !long,
        );
        let execution_price = get_execution_price<I>(
            &market.id,
            symbol_price_config,
            &index_price,
            current_oi_long,
            current_oi_short,
            open_amount,
            long,
            long,
            true,
        );

        let fee_config: &FeeConfig = dynamic_object_field::borrow(&market.id, FEE_CONFIG_DYNAMIC_KEY);
        let (referral_rate, referrer) = get_referral_data(&market.referrals, owner);
        let (result, fee) = orders::execute_open_market_order(
            order,
            vault,
            symbol,
            fee_config,
            reserving_fee_model,
            funding_fee_model,
            &collateral_price,
            &execution_price,
            referral_rate,
            long,
            lp_supply_amount,
            timestamp,
            oi_funding_enabled,
        );

        let (position, referral_rebate, fee_rebate, scard_fee_rebate, event) =
            pool::unwrap_open_position_result_v2(result);

        let position_id = object::new(ctx);
        let position_name = PositionName<C, I, D> {
            id: object::uid_to_inner(&position_id),
            owner,
        };

        bag::add(&mut market.positions, position_name, position);

        transfer::transfer(
            PositionCap<C, I, D> { id: position_id },
            owner,
        );

        let fee_collector = fee::get_fee_collector(fee_config);
        pay_from_balance(referral_rebate, referrer, ctx);
        pay_from_balance(fee_rebate, fee_collector, ctx);

        if (balance::value(&scard_fee_rebate) > 0) {
            if (option::is_some(orders::get_scard_id_from_open_market_order(order))) {
                let scard_id = *option::borrow(orders::get_scard_id_from_open_market_order(order));
                pay_from_balance(scard_fee_rebate, object::id_to_address(&scard_id), ctx);
            } else {
                pay_from_balance(scard_fee_rebate, fee_collector, ctx);
            };
        } else {
            pay_from_balance(scard_fee_rebate, fee_collector, ctx);
        };

        event::emit(OrderExecuted {
            executor,
            order_name,
            claim: PositionClaimed {
                position_name: option::some(position_name),
                event,
            },
        });
        pay_from_balance(fee, executor, ctx);
    }

    /// Execute decrease market order using Pyth Pro (Lazer) for index and collateral prices.
    /// Because `PythProUpdateV2` is a non-key struct passed from a PTB call result, this is
    /// declared `public fun` rather than `public entry fun`.
    public fun execute_decrease_market_order_v3_1<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        oracle_registry: &OracleRegistry,
        stork_state: &StorkState,
        pyth_pro_update: &PythProUpdateV2,
        owner: address,
        order_id: address,
        position_id: address,
        ctx: &mut TxContext,
    ) {
        assert!(market.fun_mask & FUNC_MASK_EXECUTE_DECREASE_MARKET_ORDER_V3_1 == 0, ERR_FUNCTION_VERSION_EXPIRED);
        assert!(!market.vaults_locked && !market.symbols_locked, ERR_MARKET_ALREADY_LOCKED);
        check_version(market);

        let timestamp = clock::timestamp_ms(clock) / 1000;
        let oi_funding_enabled = update_symbol_oi_funding<L, I>(market, timestamp);
        let executor = tx_context::sender(ctx);
        let lp_supply_amount = lp_supply_amount(market);
        let long = parse_direction<D>();

        let (current_oi_long, current_oi_short) = get_both_sides_oi<L, I>(market);

        let position_name = PositionName<C, I, D> {
            id: object::id_from_address(position_id),
            owner,
        };
        let order_name = OrderName<C, I, D, F> {
            id: object::id_from_address(order_id),
            owner,
            position_id: option::some(position_name.id),
        };
        let order_ref: &DecreaseMarketOrder<F> = bag::borrow(&market.orders, order_name);
        let decrease_amount = orders::get_decrease_amount_market_order(order_ref);

        let order: &mut DecreaseMarketOrder<F> = bag::borrow_mut(&mut market.orders, order_name);

        let vault: &mut Vault<C> = bag::borrow_mut(
            &mut market.vaults,
            VaultName<C> {},
        );
        let symbol: &mut Symbol = bag::borrow_mut(
            &mut market.symbols,
            SymbolName<I, D> {},
        );
        let position: &mut Position<C> = bag::borrow_mut(
            &mut market.positions,
            position_name,
        );

        let vault_price_config = pool::vault_price_config(vault);
        let collateral_max_staleness_ms = (agg_price::max_interval_of(vault_price_config) as u64) * 1000;
        let normalized_collateral_price = oracle_adapter::get_validated_pyth_pro_price_v2<C>(
            oracle_registry,
            pyth_pro_update,
            stork_state,
            clock,
            collateral_max_staleness_ms,
        );
        let collateral_price = agg_price::from_normalized_price(
            vault_price_config,
            &normalized_collateral_price,
        );

        let symbol_price_config = pool::symbol_price_config(symbol);
        let index_price = get_index_price_pyth_pro<I>(
            &market.id,
            symbol_price_config,
            pyth_pro_update,
            oracle_registry,
            stork_state,
            clock,
            long,
        );
        let execution_price = get_execution_price<I>(
            &market.id,
            symbol_price_config,
            &index_price,
            current_oi_long,
            current_oi_short,
            decrease_amount,
            !long,
            long,
            false,
        );

        let fee_config: &FeeConfig = dynamic_object_field::borrow(&market.id, FEE_CONFIG_DYNAMIC_KEY);
        let (referral_rate, referrer) = get_referral_data(&market.referrals, owner);
        let fee_collector = fee::get_fee_collector(fee_config);
        let fee_rate = fee::get_fee_rate(fee_config);
        let instant_exit_fee_config = get_symbol_instant_exit_fee_config<I, D>(&market.id);

        let loss_protection_vault_name = LossProtectionVaultName<C> {};
        let (result, fee) = if (dynamic_object_field::exists_(&market.id, loss_protection_vault_name)) {
            let config: &LossProtectionVaultConfig<C> = dynamic_object_field::borrow(&market.id, loss_protection_vault_name);
            if (config.enabled) {
                let config: &mut LossProtectionVaultConfig<C> = dynamic_object_field::borrow_mut(
                    &mut market.id,
                    loss_protection_vault_name,
                );
                orders::execute_decrease_market_order_with_loss_protection(
                    order,
                    vault,
                    symbol,
                    fee_rate,
                    position,
                    reserving_fee_model,
                    funding_fee_model,
                    &collateral_price,
                    &execution_price,
                    referral_rate,
                    long,
                    lp_supply_amount,
                    &instant_exit_fee_config,
                    timestamp,
                    oi_funding_enabled,
                    &mut config.vault,
                    config.loss_percentage,
                )
            } else {
                orders::execute_decrease_market_order(
                    order,
                    vault,
                    symbol,
                    fee_config,
                    position,
                    reserving_fee_model,
                    funding_fee_model,
                    &collateral_price,
                    &execution_price,
                    referral_rate,
                    long,
                    lp_supply_amount,
                    &instant_exit_fee_config,
                    timestamp,
                    oi_funding_enabled,
                )
            }
        } else {
            orders::execute_decrease_market_order(
                order,
                vault,
                symbol,
                fee_config,
                position,
                reserving_fee_model,
                funding_fee_model,
                &collateral_price,
                &execution_price,
                referral_rate,
                long,
                lp_supply_amount,
                &instant_exit_fee_config,
                timestamp,
                oi_funding_enabled,
            )
        };

        let (to_trader, referral_rebate, fee_rebate, scard_fee_rebate, event) =
            pool::unwrap_decrease_position_result_v2(result);

        pay_from_balance(to_trader, owner, ctx);
        pay_from_balance(referral_rebate, referrer, ctx);
        pay_from_balance(fee_rebate, fee_collector, ctx);

        if (balance::value(&scard_fee_rebate) > 0) {
            if (option::is_some(orders::get_scard_id_from_decrease_market_order(order))) {
                let scard_id = *option::borrow(orders::get_scard_id_from_decrease_market_order(order));
                pay_from_balance(scard_fee_rebate, object::id_to_address(&scard_id), ctx);
            } else {
                pay_from_balance(scard_fee_rebate, fee_collector, ctx);
            };
        } else {
            pay_from_balance(scard_fee_rebate, fee_collector, ctx);
        };

        event::emit(OrderExecuted {
            executor,
            order_name,
            claim: PositionClaimed {
                position_name: option::some(position_name),
                event,
            },
        });
        pay_from_balance(fee, executor, ctx);
    }

    /// Execute decrease position order using Pyth Pro (Lazer) for index and collateral prices.
    /// Because `PythProUpdateV2` is a non-key struct passed from a PTB call result, this is
    /// declared `public fun` rather than `public entry fun`.
    public fun execute_decrease_position_order_v3_1<L, C, I, D, F>(
        clock: &Clock,
        market: &mut Market<L>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        oracle_registry: &OracleRegistry,
        stork_state: &StorkState,
        pyth_pro_update: &PythProUpdateV2,
        owner: address,
        order_id: address,
        position_id: address,
        ctx: &mut TxContext,
    ) {
        assert!(market.fun_mask & FUNC_MASK_EXECUTE_DECREASE_POSITION_ORDER_V3_1 == 0, ERR_FUNCTION_VERSION_EXPIRED);
        assert!(!market.vaults_locked && !market.symbols_locked, ERR_MARKET_ALREADY_LOCKED);
        check_version(market);

        let timestamp = clock::timestamp_ms(clock) / 1000;
        let oi_funding_enabled = update_symbol_oi_funding<L, I>(market, timestamp);
        let executor = tx_context::sender(ctx);
        let lp_supply_amount = lp_supply_amount(market);
        let long = parse_direction<D>();

        let (current_oi_long, current_oi_short) = get_both_sides_oi<L, I>(market);

        let position_name = PositionName<C, I, D> {
            id: object::id_from_address(position_id),
            owner,
        };
        let order_name = OrderName<C, I, D, F> {
            id: object::id_from_address(order_id),
            owner,
            position_id: option::some(position_name.id),
        };
        let order_ref: &DecreasePositionOrderV2<F> = bag::borrow(&market.orders, order_name);
        let decrease_amount = orders::get_decrease_amount(order_ref);

        let order: &mut DecreasePositionOrderV2<F> = bag::borrow_mut(
            &mut market.orders,
            order_name,
        );

        let vault: &mut Vault<C> = bag::borrow_mut(
            &mut market.vaults,
            VaultName<C> {},
        );
        let symbol: &mut Symbol = bag::borrow_mut(
            &mut market.symbols,
            SymbolName<I, D> {},
        );
        let position: &mut Position<C> = bag::borrow_mut(
            &mut market.positions,
            position_name,
        );

        let vault_price_config = pool::vault_price_config(vault);
        let collateral_max_staleness_ms = (agg_price::max_interval_of(vault_price_config) as u64) * 1000;
        let normalized_collateral_price = oracle_adapter::get_validated_pyth_pro_price_v2<C>(
            oracle_registry,
            pyth_pro_update,
            stork_state,
            clock,
            collateral_max_staleness_ms,
        );
        let collateral_price = agg_price::from_normalized_price(
            vault_price_config,
            &normalized_collateral_price,
        );

        let symbol_price_config = pool::symbol_price_config(symbol);
        let index_price = get_index_price_pyth_pro<I>(
            &market.id,
            symbol_price_config,
            pyth_pro_update,
            oracle_registry,
            stork_state,
            clock,
            long,
        );
        let execution_price = get_execution_price<I>(
            &market.id,
            symbol_price_config,
            &index_price,
            current_oi_long,
            current_oi_short,
            decrease_amount,
            !long,
            long,
            false,
        );

        let (fee_rate, fee_collector) = {
            let fee_config: &FeeConfig =
                dynamic_object_field::borrow(&market.id, FEE_CONFIG_DYNAMIC_KEY);
            (fee::get_fee_rate(fee_config), fee::get_fee_collector(fee_config))
        };

        let instant_exit_fee_config = position::clone_position_instant_exit_fee_config(
            &get_symbol_instant_exit_fee_config<I, D>(&market.id),
        );
        let (referral_rate, referrer) = get_referral_data(&market.referrals, owner);

        let vault_name = LossProtectionVaultName<C> {};
        let (result, fee) = if (dynamic_object_field::exists_(&market.id, vault_name)) {
            let config: &LossProtectionVaultConfig<C> = dynamic_object_field::borrow(&market.id, vault_name);
            if (config.enabled) {
                let config: &mut LossProtectionVaultConfig<C> = dynamic_object_field::borrow_mut(&mut market.id, vault_name);
                orders::execute_decrease_position_order_v2_2_with_loss_protection(
                    order,
                    vault,
                    symbol,
                    fee_rate,
                    position,
                    reserving_fee_model,
                    funding_fee_model,
                    &collateral_price,
                    &index_price,
                    &execution_price,
                    referral_rate,
                    long,
                    lp_supply_amount,
                    &instant_exit_fee_config,
                    timestamp,
                    oi_funding_enabled,
                    &mut config.vault,
                    config.loss_percentage,
                )
            } else {
                let fee_config: &FeeConfig =
                    dynamic_object_field::borrow(&market.id, FEE_CONFIG_DYNAMIC_KEY);
                orders::execute_decrease_position_order_v2_2(
                    order,
                    vault,
                    symbol,
                    fee_config,
                    position,
                    reserving_fee_model,
                    funding_fee_model,
                    &collateral_price,
                    &index_price,
                    &execution_price,
                    referral_rate,
                    long,
                    lp_supply_amount,
                    &instant_exit_fee_config,
                    timestamp,
                    oi_funding_enabled,
                )
            }
        } else {
            let fee_config: &FeeConfig =
                dynamic_object_field::borrow(&market.id, FEE_CONFIG_DYNAMIC_KEY);
            orders::execute_decrease_position_order_v2_2(
                order,
                vault,
                symbol,
                fee_config,
                position,
                reserving_fee_model,
                funding_fee_model,
                &collateral_price,
                &index_price,
                &execution_price,
                referral_rate,
                long,
                lp_supply_amount,
                &instant_exit_fee_config,
                timestamp,
                oi_funding_enabled,
            )
        };

        let (to_trader, referral_rebate, fee_rebate, scard_fee_rebate, event) =
            pool::unwrap_decrease_position_result_v2(result);

        pay_from_balance(to_trader, owner, ctx);
        pay_from_balance(referral_rebate, referrer, ctx);
        pay_from_balance(fee_rebate, fee_collector, ctx);

        if (balance::value(&scard_fee_rebate) > 0) {
            if (option::is_some(orders::get_scard_id_from_decrease_order_v2(order))) {
                let scard_id = *option::borrow(orders::get_scard_id_from_decrease_order_v2(order));
                pay_from_balance(scard_fee_rebate, object::id_to_address(&scard_id), ctx);
            } else {
                pay_from_balance(scard_fee_rebate, fee_collector, ctx);
            };
        } else {
            pay_from_balance(scard_fee_rebate, fee_collector, ctx);
        };

        event::emit(OrderExecuted {
            executor,
            order_name,
            claim: PositionClaimed {
                position_name: option::some(position_name),
                event,
            },
        });
        pay_from_balance(fee, executor, ctx);
    }

    // === public read functions ===

    public fun rebase_fee_model<L>(market: &Market<L>): &ID {
        &market.rebase_fee_model
    }

    public fun vault<L, C>(market: &Market<L>): &Vault<C> {
        bag::borrow(&market.vaults, VaultName<C> {})
    }

    public fun symbol<L, I, D>(market: &Market<L>): &Symbol {
        bag::borrow(&market.symbols, SymbolName<I, D> {})
    }

    public fun position<L, C, I, D>(
        market: &Market<L>,
        id: ID,
        owner: address,
    ): &Position<C> {
        bag::borrow(&market.positions, PositionName<C, I, D> { id, owner })
    }

    public fun lp_supply_amount<L>(market: &Market<L>): Decimal {
        // LP decimal is 6
        decimal::div_by_u64(
            decimal::from_u64(balance::supply_value(&market.lp_supply)),
            1_000_000,
        )
    }

    public fun parse_direction<D>(): bool {
        let direction = type_name::get<D>();
        if (direction == type_name::get<LONG>()) {
            true
        } else {
            assert!(
                direction == type_name::get<SHORT>(),
                ERR_INVALID_DIRECTION,
            );
            false
        }
    }

    // Returns configured min fee, falls back to ORDER_MIN_FEE if not set.
    public fun order_min_fee<L>(market: &Market<L>): u64 {
        if (dynamic_object_field::exists_(&market.id, ORDER_CONFIG_DYNAMIC_KEY)) {
            let oc: &OrderConfig = dynamic_object_field::borrow(
                &market.id,
                ORDER_CONFIG_DYNAMIC_KEY,
            );
            oc.min_fee
        } else {
            ORDER_MIN_FEE
        }
    }

    // Returns configured min collateral value, falls back to ORDER_MIN_COLLATERAL_VALUE if not set.
    public fun order_min_collateral_value<L>(market: &Market<L>): u64 {
        if (dynamic_object_field::exists_(&market.id, ORDER_CONFIG_DYNAMIC_KEY)) {
            let oc: &OrderConfig = dynamic_object_field::borrow(
                &market.id,
                ORDER_CONFIG_DYNAMIC_KEY,
            );
            oc.min_collateral_value
        } else {
            ORDER_MIN_COLLATERAL_VALUE
        }
    }

    // Position Operations
    fun get_symbol_instant_exit_fee_config<I, D>(
        market_id: &UID,
    ) : PositionInstantExitFeeConfig {
        let symbol_name = SymbolName<I, D> {};
        if (dynamic_object_field::exists_(market_id, symbol_name)) {
            let config: &SymbolConfig = dynamic_object_field::borrow(market_id, symbol_name);
            config.instant_exit_fee_config
        } else {
            // Default config if SymbolConfig doesn't exist
            position::default_position_instant_exit_fee_config()
        }
    }

    entry fun set_symbol_max_opening_size<L, I, D>(
        _a: &AdminCap,
        market: &mut Market<L>,
        limit: u256,
        enabled: bool,
        ctx: &mut TxContext,
    ) {
        let symbol_name = SymbolName<I, D> {};
        if (dynamic_object_field::exists_(&market.id, symbol_name)) {
            let config: &mut SymbolConfig = dynamic_object_field::borrow_mut(
                &mut market.id,
                symbol_name,
            );
            config.max_opening_size = decimal::from_raw(limit);
            config.max_opening_size_enabled = enabled;
        } else {
            dynamic_object_field::add(
                &mut market.id,
                symbol_name,
                SymbolConfig {
                    id: object::new(ctx),
                    max_opening_size: decimal::from_raw(limit),
                    max_opening_size_enabled: enabled,
                    max_opening_size_per_position: decimal::zero(),
                    max_opening_size_per_position_enabled: false,
                    instant_exit_fee_config: position::default_position_instant_exit_fee_config(),
                },
            );
        }
    }

    entry fun set_symbol_max_opening_size_per_position<L, I, D>(
        _a: &AdminCap,
        market: &mut Market<L>,
        limit: u256,
        enabled: bool,
        ctx: &mut TxContext,
    ) {
        let symbol_name = SymbolName<I, D> {};
        if (dynamic_object_field::exists_(&market.id, symbol_name)) {
            let config: &mut SymbolConfig = dynamic_object_field::borrow_mut(
                &mut market.id,
                symbol_name,
            );
            config.max_opening_size_per_position = decimal::from_raw(limit);
            config.max_opening_size_per_position_enabled = enabled;
        } else {
            dynamic_object_field::add(
                &mut market.id,
                symbol_name,
                SymbolConfig {
                    id: object::new(ctx),
                    max_opening_size: decimal::zero(),
                    max_opening_size_enabled: false,
                    max_opening_size_per_position: decimal::from_raw(limit),
                    max_opening_size_per_position_enabled: enabled,
                    instant_exit_fee_config: position::default_position_instant_exit_fee_config(),
                },
            );
        }
    }

    entry fun init_symbol_config<L, I, D>(
        _a: &AdminCap,
        market: &mut Market<L>,
        ctx: &mut TxContext,
    ) {
        let symbol_name = SymbolName<I, D> {};
        if (!dynamic_object_field::exists_(&market.id, symbol_name)) {
            dynamic_object_field::add(
                &mut market.id,
                symbol_name,
                SymbolConfig {
                    id: object::new(ctx),
                    max_opening_size: decimal::zero(),
                    max_opening_size_enabled: false,
                    max_opening_size_per_position: decimal::zero(),
                    max_opening_size_per_position_enabled: false,
                    instant_exit_fee_config: position::default_position_instant_exit_fee_config(),
                },
            );
        }
    }

    entry fun set_symbol_instant_exit_fee_config<L, I, D>(
        _a: &AdminCap,
        market: &mut Market<L>,
        tier_1_duration_threshold: u64,
        tier_1_fee_enabled: bool,
        tier_1_fee_bps: u128,
        tier_2_duration_threshold: u64,
        tier_2_fee_enabled: bool,
        tier_2_fee_bps: u128,
        tier_3_duration_threshold: u64,
        tier_3_fee_enabled: bool,
        tier_3_fee_bps: u128,
        ctx: &mut TxContext,
    ) {
        let symbol_name = SymbolName<I, D> {};
        if (dynamic_object_field::exists_(&market.id, symbol_name)) {
            let config: &mut SymbolConfig = dynamic_object_field::borrow_mut(
                &mut market.id,
                symbol_name,
            );
            config.instant_exit_fee_config = position::set_position_instant_exit_fee_config(
                &mut config.instant_exit_fee_config,
                tier_1_duration_threshold,
                tier_1_fee_enabled,
                rate::from_raw(tier_1_fee_bps),
                tier_2_duration_threshold,
                tier_2_fee_enabled,
                rate::from_raw(tier_2_fee_bps),
                tier_3_duration_threshold,
                tier_3_fee_enabled,
                rate::from_raw(tier_3_fee_bps),
            );
        } else {
            dynamic_object_field::add(
                &mut market.id,
                symbol_name,
                SymbolConfig {
                    id: object::new(ctx),
                    max_opening_size: decimal::zero(),
                    max_opening_size_enabled: false,
                    max_opening_size_per_position: decimal::zero(),
                    max_opening_size_per_position_enabled: false,
                    instant_exit_fee_config: position::new_position_instant_exit_fee_config(
                        tier_1_duration_threshold,
                        rate::from_raw(tier_1_fee_bps),
                        tier_1_fee_enabled,
                        tier_2_duration_threshold,
                        rate::from_raw(tier_2_fee_bps),
                        tier_2_fee_enabled,
                        tier_3_duration_threshold,
                        rate::from_raw(tier_3_fee_bps),
                        tier_3_fee_enabled,
                    ),
                },
            );
        }
    }

    /// ==== Funding Admin Functions ====

    /// Create a new oi funding model
    /// Create funding state for a symbol
    entry fun create_symbol_funding<L, I>(
        _a: &AdminCap,
        market: &mut Market<L>,
        multiplier: u256,
        exponent: u256,
        max: u128,
        c: &Clock,
        ctx: &mut TxContext,
    ) {
        // check package version
        check_version(market);
        
        // Create funding state
        let (state, state_key) = funding::create_funding_state<I>(
            c,
            multiplier,
            exponent,
            max,
            ctx,
        );
        dynamic_object_field::add(
            &mut market.id,
            state_key,
            state,
        );
    }

    // Update funding model parameters for a symbol
    entry fun update_symbol_funding_params<L, I>(
        _a: &AdminCap,
        market: &mut Market<L>,
        multiplier: u256,
        exponent: u256,
        max: u128,
    ) {
        let state_key = funding::new_funding_state_key<I>();
        let state: &mut FundingState = dynamic_object_field::borrow_mut(
            &mut market.id,
            state_key,
        );
        funding::update_funding_model_params(state, multiplier, exponent, max);
    }

    // Set funding state enabled for a symbol
    entry fun set_symbol_funding_enabled<L, I>(
        _a: &AdminCap,
        market: &mut Market<L>,
        enabled: bool,
    ) {
        let state_key = funding::new_funding_state_key<I>();
        let state: &mut FundingState = dynamic_object_field::borrow_mut(
            &mut market.id,
            state_key,
        );
        funding::set_funding_state_enabled(state, enabled);
    }

    entry fun set_trading_price_config_for_feeder<L>(
        _a: &AdminCap,
        market: &mut Market<L>,
        feeder: &PythFeederV1,
        max_interval: u64,
        max_confidence: u64,
        use_confidence_adjusted_price: bool,
        confidence_adjust_percentage: u256,
        ctx: &mut TxContext,
    ) {
        // check package version
        check_version(market);
        let key = TradingFeederKey { id: object::id(feeder) };
        let cap = decimal::from_raw(confidence_adjust_percentage);
        assert!(decimal::le(&cap, &decimal::from_u64(1)), ERR_INVALID_DECIMAL_VALUE);
        if (dynamic_object_field::exists_(&market.id, key)) {
            let bounds_mut: &mut TradingFeederPriceConfig =
                dynamic_object_field::borrow_mut(&mut market.id, key);
            bounds_mut.max_interval = max_interval;
            bounds_mut.max_confidence = max_confidence;
            bounds_mut.use_confidence_adjusted_price = use_confidence_adjusted_price;
            bounds_mut.confidence_adjust_percentage = cap;
        } else {
            dynamic_object_field::add(
                &mut market.id,
                key,
                TradingFeederPriceConfig {
                    id: object::new(ctx),
                    max_interval,
                    max_confidence,
                    use_confidence_adjusted_price,
                    confidence_adjust_percentage: cap,
                },
            );
        }
    }

    public fun remove_trading_price_config_for_feeder<L>(
        _a: &AdminCap,
        market: &mut Market<L>,
        feeder: &PythFeederV1,
    ): TradingFeederPriceConfig {
        // check package version
        check_version(market);
        let key = TradingFeederKey { id: object::id(feeder) };
        dynamic_object_field::remove(&mut market.id, key)
    }

    entry fun set_trading_price_config_for_pyth_pro_v1<L, I>(
        _a: &AdminCap,
        market: &mut Market<L>,
        max_interval: u64,
        max_confidence: u64,
        use_confidence_adjusted_price: bool,
        confidence_adjust_percentage: u256,
        ctx: &mut TxContext,
    ) {
        check_version(market);
        let key = TradingPythProKeyV1<I> {};
        let cap = decimal::from_raw(confidence_adjust_percentage);
        assert!(decimal::le(&cap, &decimal::from_u64(1)), ERR_INVALID_DECIMAL_VALUE);
        if (dynamic_object_field::exists_(&market.id, key)) {
            let bounds_mut: &mut TradingPythProConfigV1 =
                dynamic_object_field::borrow_mut(&mut market.id, key);
            bounds_mut.max_interval = max_interval;
            bounds_mut.max_confidence = max_confidence;
            bounds_mut.use_confidence_adjusted_price = use_confidence_adjusted_price;
            bounds_mut.confidence_adjust_percentage = cap;
        } else {
            dynamic_object_field::add(
                &mut market.id,
                key,
                TradingPythProConfigV1 {
                    id: object::new(ctx),
                    max_interval,
                    max_confidence,
                    use_confidence_adjusted_price,
                    confidence_adjust_percentage: cap,
                },
            );
        }
    }

    public fun remove_trading_price_config_for_pyth_pro_v1<L, I>(
        _a: &AdminCap,
        market: &mut Market<L>,
    ): TradingPythProConfigV1 {
        check_version(market);
        let key = TradingPythProKeyV1<I> {};
        dynamic_object_field::remove(&mut market.id, key)
    }

    fun get_vault_amount_config<L, C>(market: &Market<L>): Option<VaultAmountConfig> {
        let key = VaultAmountConfigKey<C> {};
        if (dynamic_field::exists_(&market.id, key)) {
            let config = *dynamic_field::borrow(&market.id, key);
            option::some(config)
        } else {
            option::none()
        }
    }

    fun get_swap_price_timestamp_config<L>(market: &Market<L>): Option<SwapPriceTimestampConfig> {
        let key = SwapPriceTimestampConfigKey {};
        if (dynamic_field::exists_(&market.id, key)) {
            let config = *dynamic_field::borrow(&market.id, key);
            option::some(config)
        } else {
            option::none()
        }
    }

    fun exists_trading_price_config_for_feeder(
        parent_id: &UID,
        feeder: &PythFeederV1,
    ): bool {
        let key = TradingFeederKey { id: object::id(feeder) };
        dynamic_object_field::exists_(parent_id, key)
    }

    fun borrow_trading_price_config_for_feeder(
        parent_id: &UID,
        feeder: &PythFeederV1,
    ): &TradingFeederPriceConfig {
        let key = TradingFeederKey { id: object::id(feeder) };
        dynamic_object_field::borrow(parent_id, key)
    }

    // === Price Impact Functions ===

    /// Checks if price impact is configured and enabled for a symbol.
    /// Returns true if config exists and is enabled, false otherwise.
    fun get_price_impact_config_if_enabled<I>(
        market_id: &UID,
    ): Option<Rate> {
        let config_key = price_impact::new_config_key<I>();

        if (!dynamic_object_field::exists_(market_id, config_key)) {
            return option::none()
        };

        let config: &PriceImpactConfig = dynamic_object_field::borrow(market_id, config_key);

        if (!price_impact::is_enabled(config)) {
            return option::none()
        };

        // Return a dummy rate to indicate config is enabled
        // We'll fetch the actual config again when computing spread
        option::some(rate::zero())
    }

    /// Computes the price impact spread rate for a symbol.
    /// Takes both long and short OI to calculate skew-based spread.
    /// Must be called when price impact is known to be enabled.
    fun compute_price_impact_spread<I>(
        market_id: &UID,
        original_price: &AggPrice,
        current_oi_long: Decimal,
        current_oi_short: Decimal,
        open_amount: u64,
        is_long: bool,
    ): Rate {
        let config_key = price_impact::new_config_key<I>();
        let config: &PriceImpactConfig = dynamic_object_field::borrow(market_id, config_key);

        // Calculate new position size in value terms
        let new_position_size = agg_price::coins_to_value(original_price, open_amount);

        // Get max OI for both sides
        let max_oi_long = price_impact::max_oi_long(config);
        let max_oi_short = price_impact::max_oi_short(config);

        // Fall back to SymbolConfig.max_opening_size if not set in PriceImpactConfig
        let max_oi_long = if (decimal::is_zero(&max_oi_long)) {
            let symbol_name = SymbolName<I, LONG> {};
            if (dynamic_object_field::exists_(market_id, symbol_name)) {
                let symbol_config: &SymbolConfig = dynamic_object_field::borrow(market_id, symbol_name);
                symbol_config.max_opening_size
            } else {
                decimal::zero()
            }
        } else {
            max_oi_long
        };

        let max_oi_short = if (decimal::is_zero(&max_oi_short)) {
            let symbol_name = SymbolName<I, SHORT> {};
            if (dynamic_object_field::exists_(market_id, symbol_name)) {
                let symbol_config: &SymbolConfig = dynamic_object_field::borrow(market_id, symbol_name);
                symbol_config.max_opening_size
            } else {
                decimal::zero()
            }
        } else {
            max_oi_short
        };

        // Compute spread rate based on which side we're trading
        let (current_oi_this, current_oi_opposite, max_oi_this, max_oi_opposite) = if (is_long) {
            (current_oi_long, current_oi_short, max_oi_long, max_oi_short)
        } else {
            (current_oi_short, current_oi_long, max_oi_short, max_oi_long)
        };

        price_impact::compute_average_spread_rate(
            config,
            current_oi_this,
            new_position_size,
            current_oi_opposite,
            max_oi_this,
            max_oi_opposite,
        )
    }

    /// Applies price impact to an index price.
    /// This is a pure function that takes pre-computed spread rate.
    fun apply_price_impact_to_price(
        price_config: &agg_price::AggPriceConfig,
        original_price: Decimal,
        spread_rate: Rate,
        is_long: bool,
        is_opening: bool,
    ): AggPrice {
        price_impact::apply_price_impact(
            price_config,
            original_price,
            spread_rate,
            is_long,
            is_opening,
        )
    }

    /// Gets both sides' OI for price impact calculation.
    /// Returns (long_oi, short_oi)
    fun get_both_sides_oi<L, I>(market: &Market<L>): (Decimal, Decimal) {
        let long_oi = {
            let long_symbol_name = SymbolName<I, LONG> {};
            if (bag::contains(&market.symbols, long_symbol_name)) {
                let long_symbol: &Symbol = bag::borrow(&market.symbols, long_symbol_name);
                pool::symbol_opening_size(long_symbol)
            } else {
                decimal::zero()
            }
        };
        let short_oi = {
            let short_symbol_name = SymbolName<I, SHORT> {};
            if (bag::contains(&market.symbols, short_symbol_name)) {
                let short_symbol: &Symbol = bag::borrow(&market.symbols, short_symbol_name);
                pool::symbol_opening_size(short_symbol)
            } else {
                decimal::zero()
            }
        };
        (long_oi, short_oi)
    }

    // === Price Helpers ===

    fun get_index_price_v1(
        market_id: &UID,
        spc: &agg_price::AggPriceConfig,
        feeder: &PythFeederV1,
        timestamp: u64,
        use_config_interval: bool,
        long: bool,
    ): AggPrice {
        if (exists_trading_price_config_for_feeder(market_id, feeder)) {
            let b = borrow_trading_price_config_for_feeder(market_id, feeder);
            let interval = if (use_config_interval) { b.max_interval } else { agg_price::max_interval_of(spc) };
            agg_price::parse_pyth_feeder_with_trading_price_config_v1_1(
                spc, feeder, timestamp, interval,
                b.max_confidence, b.use_confidence_adjusted_price, b.confidence_adjust_percentage, !long,
            )
        } else {
            agg_price::parse_pyth_feeder_v1_1(spc, feeder, timestamp)
        }
    }

    fun exists_trading_price_config_for_pyth_pro<I>(
        parent_id: &UID,
    ): bool {
        let key = TradingPythProKeyV1<I> {};
        dynamic_object_field::exists_(parent_id, key)
    }

    fun borrow_trading_price_config_for_pyth_pro<I>(
        parent_id: &UID,
    ): &TradingPythProConfigV1 {
        let key = TradingPythProKeyV1<I> {};
        dynamic_object_field::borrow(parent_id, key)
    }

    fun get_index_price_pyth_pro<I>(
        market_id: &UID,
        spc: &agg_price::AggPriceConfig,
        pyth_pro_update: &PythProUpdateV2,
        oracle_registry: &OracleRegistry,
        stork_state: &StorkState,
        clock: &Clock,
        adjust_down: bool,
    ): AggPrice {
        if (exists_trading_price_config_for_pyth_pro<I>(market_id)) {
            let b = borrow_trading_price_config_for_pyth_pro<I>(market_id);
            let np = oracle_adapter::get_validated_pyth_pro_price_v2<I>(
                oracle_registry,
                pyth_pro_update,
                stork_state,
                clock,
                (b.max_interval as u64) * 1000,
            );
            agg_price::from_normalized_price_with_trading_price_config(
                spc, &np, b.max_confidence, b.use_confidence_adjusted_price, b.confidence_adjust_percentage, adjust_down,
            )
        } else {
            let np = oracle_adapter::get_validated_pyth_pro_price_v2<I>(
                oracle_registry,
                pyth_pro_update,
                stork_state,
                clock,
                (agg_price::max_interval_of(spc) as u64) * 1000,
            );
            agg_price::from_normalized_price(spc, &np)
        }
    }

    fun get_execution_price<I>(
        market_id: &UID,
        spc: &agg_price::AggPriceConfig,
        index_price: &AggPrice,
        oi_long: Decimal,
        oi_short: Decimal,
        amount: u64,
        spread_long: bool,
        long: bool,
        is_opening: bool,
    ): AggPrice {
        if (option::is_some(&get_price_impact_config_if_enabled<I>(market_id))) {
            let spread = compute_price_impact_spread<I>(market_id, index_price, oi_long, oi_short, amount, spread_long);
            apply_price_impact_to_price(spc, agg_price::price_of(index_price), spread, long, is_opening)
        } else {
            agg_price::from_price(spc, agg_price::price_of(index_price))
        }
    }

    // === Price Impact Admin Functions ===

    /// Initializes price impact configuration for a symbol (applies to both directions).
    /// This creates a new PriceImpactConfig as a dynamic object field.
    entry fun init_price_impact_config<L, I>(
        _a: &AdminCap,
        market: &mut Market<L>,
        enabled: bool,
        base_spread_rate: u128,
        max_dynamic_spread_rate: u128,
        max_total_spread_rate: u128,
        impact_exponent: u256,
        max_oi_long: u256,
        max_oi_short: u256,
        reference_size: u256,
        ctx: &mut TxContext,
    ) {
        check_version(market);
        let config_key = price_impact::new_config_key<I>();

        // Only add if not already exists
        if (!dynamic_object_field::exists_(&market.id, config_key)) {
            let config = price_impact::new_price_impact_config(
                ctx,
                enabled,
                base_spread_rate,
                max_dynamic_spread_rate,
                max_total_spread_rate,
                impact_exponent,
                max_oi_long,
                max_oi_short,
                reference_size,
            );
            dynamic_object_field::add(&mut market.id, config_key, config);
        }
    }

    /// Updates the price impact configuration for a symbol.
    entry fun set_price_impact_config<L, I>(
        _a: &AdminCap,
        market: &mut Market<L>,
        base_spread_rate: u128,
        max_dynamic_spread_rate: u128,
        max_total_spread_rate: u128,
        impact_exponent: u256,
        max_oi_long: u256,
        max_oi_short: u256,
        reference_size: u256,
        ctx: &mut TxContext,
    ) {
        check_version(market);
        let config_key = price_impact::new_config_key<I>();

        if (dynamic_object_field::exists_(&market.id, config_key)) {
            let config: &mut PriceImpactConfig = dynamic_object_field::borrow_mut(
                &mut market.id,
                config_key,
            );
            price_impact::update_config(
                config,
                base_spread_rate,
                max_dynamic_spread_rate,
                max_total_spread_rate,
                impact_exponent,
                max_oi_long,
                max_oi_short,
                reference_size,
            );
        } else {
            // Create new config if doesn't exist
            let config = price_impact::new_price_impact_config(
                ctx,
                true, // default to enabled when creating
                base_spread_rate,
                max_dynamic_spread_rate,
                max_total_spread_rate,
                impact_exponent,
                max_oi_long,
                max_oi_short,
                reference_size,
            );
            dynamic_object_field::add(&mut market.id, config_key, config);
        }
    }

    /// Enables or disables price impact for a symbol.
    entry fun set_price_impact_enabled<L, I>(
        _a: &AdminCap,
        market: &mut Market<L>,
        enabled: bool,
    ) {
        check_version(market);
        let config_key = price_impact::new_config_key<I>();

        // Only update if config exists
        if (dynamic_object_field::exists_(&market.id, config_key)) {
            let config: &mut PriceImpactConfig = dynamic_object_field::borrow_mut(
                &mut market.id,
                config_key,
            );
            price_impact::set_enabled(config, enabled);
        }
    }

    // === Swap Impact Fee Admin Functions ===

    // Max impact rate cap: 10%
    const MAX_SWAP_IMPACT_RATE: u128 = 100_000_000_000_000_000;

    entry fun set_swap_impact_config<L>(
        _a: &AdminCap,
        market: &mut Market<L>,
        enabled: bool,
        impact_multiplier: u256,
        max_impact_rate: u128,
        ctx: &mut TxContext,
    ) {
        check_version(market);

        let multiplier = decimal::from_raw(impact_multiplier);
        assert!(!decimal::is_zero(&multiplier), ERR_INVALID_SWAP_IMPACT_MULTIPLIER);
        assert!(max_impact_rate <= MAX_SWAP_IMPACT_RATE, ERR_SWAP_IMPACT_RATE_EXCEEDS_CAP);

        let key = SwapImpactConfigKey {};
        let max_rate = rate::from_raw(max_impact_rate);
        if (dynamic_object_field::exists_(&market.id, key)) {
            let config_mut: &mut SwapImpactConfig =
                dynamic_object_field::borrow_mut(&mut market.id, key);
            config_mut.enabled = enabled;
            config_mut.impact_multiplier = multiplier;
            config_mut.max_impact_rate = max_rate;
        } else {
            dynamic_object_field::add(
                &mut market.id,
                key,
                SwapImpactConfig {
                    id: object::new(ctx),
                    enabled,
                    impact_multiplier: multiplier,
                    max_impact_rate: max_rate,
                },
            );
        }
    }

    public fun remove_swap_impact_config<L>(
        _a: &AdminCap,
        market: &mut Market<L>,
    ): SwapImpactConfig {
        check_version(market);
        dynamic_object_field::remove(&mut market.id, SwapImpactConfigKey {})
    }

    fun compute_swap_impact_fee_value<L>(
        market: &Market<L>,
        swap_value: Decimal,
        total_vaults_value: Decimal,
    ): Decimal {
        let key = SwapImpactConfigKey {};
        if (!dynamic_object_field::exists_(&market.id, key)) { return decimal::zero() };
        let config: &SwapImpactConfig = dynamic_object_field::borrow(&market.id, key);
        if (!config.enabled) { return decimal::zero() };

        // utilization = swap_value / total_vaults_value (as Rate)
        let utilization = decimal::to_rate(decimal::div(swap_value, total_vaults_value));
        // raw_impact_rate = multiplier × utilization  (Decimal × Rate → Decimal → Rate)
        let raw_impact_rate = decimal::to_rate(decimal::mul_with_rate(config.impact_multiplier, utilization));
        let impact_rate = if (rate::gt(&raw_impact_rate, &config.max_impact_rate)) {
            config.max_impact_rate
        } else {
            raw_impact_rate
        };
        decimal::mul_with_rate(swap_value, impact_rate)
    }

    // === EMA Volatility Fee Admin Functions ===

    // Max volatility fee rate: 10%
    const MAX_EMA_VOLATILITY_FEE_RATE: u128 = 100_000_000_000_000_000;

    entry fun set_ema_volatility_fee_config<L>(
        _a: &AdminCap,
        market: &mut Market<L>,
        enabled: bool,
        multiplier: u256,
        max_fee_rate: u128,
        ctx: &mut TxContext,
    ) {
        check_version(market);

        let m = decimal::from_raw(multiplier);
        assert!(!decimal::is_zero(&m), ERR_INVALID_EMA_VOLATILITY_MULTIPLIER);
        assert!(max_fee_rate <= MAX_EMA_VOLATILITY_FEE_RATE, ERR_EMA_VOLATILITY_RATE_EXCEEDS_CAP);

        let key = EmaVolatilityFeeConfigKey {};
        let max_rate = rate::from_raw(max_fee_rate);
        if (dynamic_object_field::exists_(&market.id, key)) {
            let cfg: &mut EmaVolatilityFeeConfig = dynamic_object_field::borrow_mut(&mut market.id, key);
            cfg.enabled = enabled;
            cfg.multiplier = m;
            cfg.max_fee_rate = max_rate;
        } else {
            dynamic_object_field::add(
                &mut market.id,
                key,
                EmaVolatilityFeeConfig { id: object::new(ctx), enabled, multiplier: m, max_fee_rate: max_rate },
            );
        }
    }

    public fun remove_ema_volatility_fee_config<L>(
        _a: &AdminCap,
        market: &mut Market<L>,
    ): EmaVolatilityFeeConfig {
        check_version(market);
        dynamic_object_field::remove(&mut market.id, EmaVolatilityFeeConfigKey {})
    }

    fun compute_ema_volatility_fee_value<L>(
        market: &Market<L>,
        source_feeder: &PythFeederV1,
        dest_feeder: &PythFeederV1,
        swap_value: Decimal,
    ): Decimal {
        let key = EmaVolatilityFeeConfigKey {};
        if (!dynamic_object_field::exists_(&market.id, key)) { return decimal::zero() };
        let cfg: &EmaVolatilityFeeConfig = dynamic_object_field::borrow(&market.id, key);
        if (!cfg.enabled) { return decimal::zero() };

        // Pyth always provides EMA — compute divergence from both feeders unconditionally
        let source_div = agg_price::compute_ema_divergence_rate_v1(source_feeder);
        let dest_div = agg_price::compute_ema_divergence_rate_v1(dest_feeder);

        // Take the larger divergence — either leg being volatile creates pool risk
        let max_div = if (rate::gt(&source_div, &dest_div)) { source_div } else { dest_div };
        if (rate::is_zero(&max_div)) { return decimal::zero() };

        // fee_rate = min(multiplier × max_div, max_fee_rate)
        let raw_fee_rate = decimal::to_rate(decimal::mul_with_rate(cfg.multiplier, max_div));
        let fee_rate = if (rate::gt(&raw_fee_rate, &cfg.max_fee_rate)) {
            cfg.max_fee_rate
        } else {
            raw_fee_rate
        };
        decimal::mul_with_rate(swap_value, fee_rate)
    }
}
