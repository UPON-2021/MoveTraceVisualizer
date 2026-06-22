
module sudo_core::pool {
    use std::option::{Self, Option};
    use std::type_name::{Self, TypeName};

    use sui::object::{Self, ID};
    use sui::vec_set::{Self, VecSet};
    use sui::balance::{Self, Balance};
    use sui::event;

    use sudo_core::admin::AdminCap;
    use sudo_core::rate::{Self, Rate};
    use sudo_core::srate::{Self, SRate};
    use sudo_core::decimal::{Self, Decimal};
    use sudo_core::sdecimal::{Self, SDecimal};
    use sudo_core::model::{
        Self, RebaseFeeModel, ReservingFeeModel, FundingFeeModel,
    };
    use sudo_core::agg_price::{Self, AggPrice, AggPriceConfig};
    use sudo_core::fee::{Self, FeeConfig};
    use sudo_core::position::{Self, Position, PositionConfig, PositionInstantExitFeeConfig};

    friend sudo_core::orders;
    friend sudo_core::market;
    friend sudo_core::funding;

    // === FEE CONSTS ===
    const TREASURY_FEE_PERCENTAGE: u8 = 25;

    // === Storage ===

    struct Vault<phantom C> has store {
        enabled: bool,
        weight: Decimal,
        reserving_fee_model: ID,
        price_config: AggPriceConfig,

        last_update: u64,
        liquidity: Balance<C>,
        reserved_amount: u64,
        unrealised_reserving_fee_amount: Decimal,
        acc_reserving_rate: Rate,
    }

    struct Symbol has store {
        open_enabled: bool,
        decrease_enabled: bool,
        liquidate_enabled: bool,
        supported_collaterals: VecSet<TypeName>,
        funding_fee_model: ID,
        price_config: AggPriceConfig,

        last_update: u64,
        opening_amount: u64,
        opening_size: Decimal,
        realised_pnl: SDecimal,
        unrealised_funding_fee_value: SDecimal,
        acc_funding_rate: SRate,
    }

    struct LossProtectionVault<phantom C> has store {
        balance: Balance<C>,
    }

    /// Config for min/max vault liquidity amounts. 0 means no limit.
    /// - min_amount: vault must have at least this much after withdraw/swap_out
    /// - max_amount: vault cannot exceed this after deposit/swap_in
    struct VaultAmountConfig has copy, drop, store {
        min_amount: u64,
        max_amount: u64,
    }

    // === Cache State ===

    struct OpenPositionResult<phantom C> {
        position: Position<C>,
        rebate: Balance<C>,
        event: OpenPositionSuccessEvent,
    }

    struct DecreasePositionResult<phantom C> {
        to_trader: Balance<C>,
        rebate: Balance<C>,
        event: DecreasePositionSuccessEvent,
    }

    struct OpenPositionResultV1_2<phantom C> {
        position: Position<C>,
        rebate: Balance<C>,
        treasury_fee: Balance<C>,
        event: OpenPositionSuccessEventV1_2,
    }

    struct DecreasePositionResultV1_2<phantom C> {
        to_trader: Balance<C>,
        rebate: Balance<C>,
        treasury_fee: Balance<C>,
        event: DecreasePositionSuccessEventV1_2,
    }

    struct OpenPositionResultV1_3<phantom C> {
        position: Position<C>,
        rebate: Balance<C>,
        scard_rebate: Balance<C>,
        treasury_fee: Balance<C>,
        event: OpenPositionSuccessEventV1_3,
    }

    struct OpenPositionResultV2<phantom C> {
        position: Position<C>,
        rebate: Balance<C>,
        scard_rebate: Balance<C>,
        treasury_fee: Balance<C>,
        event: OpenPositionSuccessEventV2,
    }

    struct DecreasePositionResultV1_3<phantom C> {
        to_trader: Balance<C>,
        rebate: Balance<C>,
        scard_rebate: Balance<C>,
        treasury_fee: Balance<C>,
        event: DecreasePositionSuccessEventV1_3,
    }
    struct DecreasePositionResultV2<phantom C> {
        to_trader: Balance<C>,
        rebate: Balance<C>,
        scard_rebate: Balance<C>,
        treasury_fee: Balance<C>,
        event: DecreasePositionSuccessEventV2,
    }
    // === Position Events ===

    struct OpenPositionSuccessEvent has copy, drop {
        position_config: PositionConfig,
        collateral_price: Decimal,
        index_price: Decimal,
        open_amount: u64,
        open_fee_amount: u64,
        reserve_amount: u64,
        collateral_amount: u64,
        rebate_amount: u64,
    }


    struct OpenPositionSuccessEventV1_2 has copy, drop {
        position_config: PositionConfig,
        collateral_price: Decimal,
        index_price: Decimal,
        open_amount: u64,
        open_fee_amount: u64,
        reserve_amount: u64,
        collateral_amount: u64,
        rebate_amount: u64,
        treasury_fee_amount: u64,
    }

    struct OpenPositionSuccessEventV1_3 has copy, drop {
        position_config: PositionConfig,
        collateral_price: Decimal,
        index_price: Decimal,
        open_amount: u64,
        open_fee_amount: u64,
        reserve_amount: u64,
        collateral_amount: u64,
        rebate_amount: u64,
        scard_rebate_amount: u64,
        treasury_fee_amount: u64,
    }

    struct OpenPositionSuccessEventV2 has copy, drop {
        position_config: PositionConfig,
        collateral_price: Decimal,
        index_price: Decimal,
        open_amount: u64,
        open_fee_amount: u64,
        reserve_amount: u64,
        collateral_amount: u64,
        rebate_amount: u64,
        scard_rebate_amount: u64,
        treasury_fee_amount: u64,
        referrer: address,
    }

    struct OpenPositionFailedEvent has copy, drop {
        position_config: PositionConfig,
        collateral_price: Decimal,
        index_price: Decimal,
        open_amount: u64,
        collateral_amount: u64,
        code: u64,
    }

    struct DecreasePositionSuccessEvent has copy, drop {
        collateral_price: Decimal,
        index_price: Decimal,
        decrease_amount: u64,
        decrease_fee_value: Decimal,
        reserving_fee_value: Decimal,
        funding_fee_value: SDecimal,
        delta_realised_pnl: SDecimal,
        closed: bool,
        has_profit: bool,
        settled_amount: u64,
        rebate_amount: u64,
    }

    struct DecreasePositionSuccessEventV1_2 has copy, drop {
        collateral_price: Decimal,
        index_price: Decimal,
        decrease_amount: u64,
        decrease_fee_value: Decimal,
        reserving_fee_value: Decimal,
        funding_fee_value: SDecimal,
        delta_realised_pnl: SDecimal,
        closed: bool,
        has_profit: bool,
        settled_amount: u64,
        rebate_amount: u64,
        treasury_fee_amount: u64,
    }

    struct DecreasePositionSuccessEventV1_3 has copy, drop {
        collateral_price: Decimal,
        index_price: Decimal,
        decrease_amount: u64,
        decrease_fee_value: Decimal,
        reserving_fee_value: Decimal,
        funding_fee_value: SDecimal,
        delta_realised_pnl: SDecimal,
        closed: bool,
        has_profit: bool,
        settled_amount: u64,
        rebate_amount: u64,
        scard_rebate_amount: u64,
        treasury_fee_amount: u64,
    }

    struct DecreasePositionSuccessEventV2 has copy, drop {
        collateral_price: Decimal,
        index_price: Decimal,
        decrease_amount: u64,
        decrease_fee_value: Decimal,
        reserving_fee_value: Decimal,
        funding_fee_value: SDecimal,
        instant_exit_fee_value: Decimal,
        instant_exit_fee_tier: u8,
        delta_realised_pnl: SDecimal,
        closed: bool,
        has_profit: bool,
        settled_amount: u64,
        referral_rebate_amount: u64,
        treasury_fee_amount: u64,
        scard_rebate_amount: u64,
        referrer: address,
    }

    struct DecreasePositionFailedEvent has copy, drop {
        collateral_price: Decimal,
        index_price: Decimal,
        decrease_amount: u64,
        code: u64,
    }

    struct LossProtectionVaultChangeEvent<phantom C> has copy, drop {
        to_loss_protection_vault_amount: u64,
        from_loss_protection_vault_amount: u64,
    }

    struct DecreaseReservedFromPositionEvent has copy, drop {
        decrease_amount: u64,
    }

    struct PledgeInPositionEvent has copy, drop {
        pledge_amount: u64,
    }

    struct RedeemFromPositionEvent has copy, drop {
        collateral_price: Decimal,
        index_price: Decimal,
        redeem_amount: u64,
    }

    struct LiquidatePositionEvent has copy, drop {
        liquidator: address,
        collateral_price: Decimal,
        index_price: Decimal,
        reserving_fee_value: Decimal,
        funding_fee_value: SDecimal,
        delta_realised_pnl: SDecimal,
        loss_amount: u64,
        liquidator_bonus_amount: u64,
    }

    struct LiquidatePositionEventV1_1 has copy, drop {
        liquidator: address,
        collateral_price: Decimal,
        index_price: Decimal,
        position_size: Decimal,
        reserving_fee_value: Decimal,
        funding_fee_value: SDecimal,
        delta_realised_pnl: SDecimal,
        loss_amount: u64,
        liquidator_bonus_amount: u64,
    }

    struct LiquidationFeeEvent has copy, drop {
        liquidation_fee_amount: u64,
        liquidation_fee_value: Decimal,
        fee_collector: address,
    }

    // === Errors ===

    // vault errors
    const ERR_VAULT_DISABLED: u64 = 1;
    const ERR_INSUFFICIENT_SUPPLY: u64 = 2;
    const ERR_INSUFFICIENT_LIQUIDITY: u64 = 3;
    // symbol errors
    const ERR_COLLATERAL_NOT_SUPPORTED: u64 = 4;
    const ERR_OPEN_DISABLED: u64 = 5;
    const ERR_DECREASE_DISABLED: u64 = 6;
    const ERR_LIQUIDATE_DISABLED: u64 = 7;
    // deposit, withdraw or swap errors
    const ERR_INVALID_SWAP_AMOUNT: u64 = 8;
    const ERR_INVALID_DEPOSIT_AMOUNT: u64 = 9;
    const ERR_INVALID_BURN_AMOUNT: u64 = 10;
    const ERR_UNEXPECTED_MARKET_VALUE: u64 = 11;
    const ERR_AMOUNT_OUT_TOO_LESS: u64 = 12;
    // model errors
    const ERR_MISMATCHED_RESERVING_FEE_MODEL: u64 = 13;
    const ERR_MISMATCHED_FUNDING_FEE_MODEL: u64 = 14;
    // vault removal error
    const ERR_VAULT_NOT_EMPTY: u64 = 15;
    const ERR_VAULT_RESERVED_AMOUNT_NOT_ZERO: u64 = 16;
    const ERR_VAULT_UNREALISED_RESERVING_FEE_NOT_ZERO: u64 = 17;
    const ERR_VAULT_EXCEEDS_MAX_AMOUNT: u64 = 18;
    const ERR_VAULT_BELOW_MIN_AMOUNT: u64 = 19;
    // symbol removal error
    const ERR_SYMBOL_POSITIONS_STILL_OPEN: u64 = 20;

    fun truncate_decimal(value: Decimal): u64 {
        // decimal's precision is 18, we need to truncate it to 6
        let value = decimal::to_raw(value);
        value = value / 1_000_000_000_000;

        (value as u64)
    }

    fun refresh_vault<C>(
        vault: &mut Vault<C>,
        reserving_fee_model: &ReservingFeeModel,
        timestamp: u64,
    ) {
        let delta_rate = vault_delta_reserving_rate(
            vault,
            reserving_fee_model,
            timestamp,
        );
        vault.acc_reserving_rate = vault_acc_reserving_rate(vault, delta_rate);
        vault.unrealised_reserving_fee_amount =
            vault_unrealised_reserving_fee_amount(vault, delta_rate);
        vault.last_update = timestamp;
    }

    fun refresh_symbol(
        symbol: &mut Symbol,
        funding_fee_model: &FundingFeeModel,
        delta_size: SDecimal,
        lp_supply_amount: Decimal,
        timestamp: u64,
    ) {
        let delta_rate = symbol_delta_funding_rate(
            symbol,
            funding_fee_model,
            delta_size,
            lp_supply_amount,
            timestamp,
        );
        symbol.acc_funding_rate = symbol_acc_funding_rate(symbol, delta_rate);
        symbol.unrealised_funding_fee_value =
            symbol_unrealised_funding_fee_value(symbol, delta_rate);
        symbol.last_update = timestamp;
    }

    public(friend) fun new_vault<C>(
        weight: u256,
        model_id: ID,
        price_config: AggPriceConfig,
    ): Vault<C> {
        Vault {
            enabled: true,
            weight: decimal::from_raw(weight),
            reserving_fee_model: model_id,
            price_config,
            last_update: 0,
            liquidity: balance::zero(),
            reserved_amount: 0,
            unrealised_reserving_fee_amount: decimal::zero(),
            acc_reserving_rate: rate::zero(),
        }
    }

    public(friend) fun mut_vault_price_config<C>(vault: &mut Vault<C>): &mut AggPriceConfig {
        &mut vault.price_config
    }

    public(friend) fun new_symbol(
        model_id: ID,
        price_config: AggPriceConfig,
    ): Symbol {
        Symbol {
            open_enabled: true,
            decrease_enabled: true,
            liquidate_enabled: true,
            supported_collaterals: vec_set::empty(),
            funding_fee_model: model_id,
            price_config,
            last_update: 0,
            opening_amount: 0,
            opening_size: decimal::zero(),
            realised_pnl: sdecimal::zero(),
            unrealised_funding_fee_value: sdecimal::zero(),
            acc_funding_rate: srate::zero(),
        }
    }

    public(friend) fun mut_symbol_price_config(symbol: &mut Symbol): &mut AggPriceConfig {
        &mut symbol.price_config
    }

    public(friend) fun add_collateral_to_symbol<C>(symbol: &mut Symbol) {
        vec_set::insert(&mut symbol.supported_collaterals, type_name::get<C>());
    }

    public(friend) fun remove_collateral_from_symbol<C>(symbol: &mut Symbol) {
        vec_set::remove(&mut symbol.supported_collaterals, &type_name::get<C>());
    }

    public(friend) fun set_symbol_status(
        symbol: &mut Symbol,
        open_enabled: bool,
        decrease_enabled: bool,
        liquidate_enabled: bool,
    ) {
        symbol.open_enabled = open_enabled;
        symbol.decrease_enabled = decrease_enabled;
        symbol.liquidate_enabled = liquidate_enabled;
    }

    public(friend) fun set_symbol_by_funding_state(
        symbol: &mut Symbol,
        acc_funding_rate: SRate,
        unrealised_funding_fee_value: SDecimal,
        timestamp: u64,
    ) {
        symbol.acc_funding_rate = acc_funding_rate;
        symbol.unrealised_funding_fee_value = unrealised_funding_fee_value;
        symbol.last_update = timestamp;
    }

    public(friend) fun destroy_symbol(
        symbol: Symbol,
    ): AggPriceConfig {
        // Enforce no positions are open before destroying the symbol.
        // Destroying a symbol with open positions would orphan reserved liquidity
        // and corrupt all funding fee accounting permanently.
        assert!(symbol.opening_amount == 0, ERR_SYMBOL_POSITIONS_STILL_OPEN);
        assert!(decimal::is_zero(&symbol.opening_size), ERR_SYMBOL_POSITIONS_STILL_OPEN);

        let Symbol {
            open_enabled: _,
            decrease_enabled: _,
            liquidate_enabled: _,
            supported_collaterals: _,
            funding_fee_model: _,
            price_config: agg_price_config,

            last_update: _,
            opening_amount: _,
            opening_size: _,
            realised_pnl: _,
            unrealised_funding_fee_value: _,
            acc_funding_rate: _
        } = symbol;

        agg_price_config
    }

    public(friend) fun destroy_vault<C>(
        vault: Vault<C>,
    ): AggPriceConfig {
        // destroy vault ignores all values and return price config
        let Vault {
            enabled: _,
            weight: _,
            reserving_fee_model: _,
            price_config: agg_price_config,

            last_update: _,
            liquidity,
            reserved_amount,
            unrealised_reserving_fee_amount,
            acc_reserving_rate: _
        } = vault;

        // Make sure the liquidity balance is empty
        assert!(balance::value(&liquidity) == 0, ERR_VAULT_NOT_EMPTY);
        assert!(reserved_amount == 0, ERR_VAULT_RESERVED_AMOUNT_NOT_ZERO);
        assert!(unrealised_reserving_fee_amount == decimal::zero(), ERR_VAULT_UNREALISED_RESERVING_FEE_NOT_ZERO);

        balance::destroy_zero(liquidity);

        agg_price_config
    }

    public(friend) fun vault_liquidity<C>(
        vault: &mut Vault<C>,
    ): &mut Balance<C> {
        &mut vault.liquidity
    }

    public(friend) fun set_vault_status<C>(
        vault: &mut Vault<C>,
        enabled: bool,
    ) {
        vault.enabled = enabled;
    }

    public(friend) fun set_vault_weight<C>(
        vault: &mut Vault<C>,
        weight: u256,
    ) {
        vault.weight = decimal::from_raw(weight);
    }

    public fun new_vault_amount_config(min_amount: u64, max_amount: u64): VaultAmountConfig {
        VaultAmountConfig { min_amount, max_amount }
    }

    // === Loss Protection Vault Functions ===

    public(friend) fun new_loss_protection_vault<C>(): LossProtectionVault<C> {
        LossProtectionVault {
            balance: balance::zero(),
        }
    }

    public(friend) fun loss_protection_vault_balance<C>(
        vault: &mut LossProtectionVault<C>,
    ): &mut Balance<C> {
        &mut vault.balance
    }

    public(friend) fun deposit_to_loss_protection_vault<C>(
        vault: &mut LossProtectionVault<C>,
        amount: Balance<C>,
    ) {
        let _ = balance::join(&mut vault.balance, amount);
    }

    public(friend) fun withdraw_from_loss_protection_vault<C>(
        vault: &mut LossProtectionVault<C>,
        amount: u64,
    ): Balance<C> {
        balance::split(&mut vault.balance, amount)
    }

    public(friend) fun loss_protection_vault_value<C>(
        vault: &LossProtectionVault<C>,
    ): u64 {
        balance::value(&vault.balance)
    }

    public(friend) fun deposit<C>(
        vault: &mut Vault<C>,
        fee_model: &RebaseFeeModel,
        price: &AggPrice,
        deposit: Balance<C>,
        min_amount_out: u64,
        lp_supply_amount: u64,
        market_value: Decimal,
        vault_value: Decimal,
        total_vaults_value: Decimal,
        total_weight: Decimal,
        amount_config: Option<VaultAmountConfig>,
    ): (u64, Decimal) {
        assert!(vault.enabled, ERR_VAULT_DISABLED);
        let deposit_amount = balance::value(&deposit);
        assert!(deposit_amount > 0, ERR_INVALID_DEPOSIT_AMOUNT);

        // check max_amount: vault liquidity + deposit must not exceed max_amount
        if (option::is_some(&amount_config)) {
            let config = *option::borrow(&amount_config);
            if (config.max_amount > 0) {
                let current = balance::value(&vault.liquidity);
                assert!(current + deposit_amount <= config.max_amount, ERR_VAULT_EXCEEDS_MAX_AMOUNT);
            };
        };

        let deposit_value = agg_price::coins_to_value(price, deposit_amount);

        // handle fee
        let fee_rate = compute_rebase_fee_rate(
            fee_model,
            true,
            decimal::add(vault_value, deposit_value),
            decimal::add(total_vaults_value, deposit_value),
            vault.weight,
            total_weight,
        );
        let fee_value = decimal::mul_with_rate(deposit_value, fee_rate);
        deposit_value = decimal::sub(deposit_value, fee_value);

        balance::join(&mut vault.liquidity, deposit);

        // handle mint
        let mint_amount = if (lp_supply_amount == 0) {
            assert!(decimal::is_zero(&market_value), ERR_UNEXPECTED_MARKET_VALUE);
            truncate_decimal(deposit_value)
        } else {
            assert!(!decimal::is_zero(&market_value), ERR_UNEXPECTED_MARKET_VALUE);
            let exchange_rate = decimal::to_rate(
                decimal::div(deposit_value, market_value)
            );
            decimal::floor_u64(
                decimal::mul_with_rate(
                    decimal::from_u64(lp_supply_amount),
                    exchange_rate,
                )
            )
        };
        assert!(mint_amount >= min_amount_out, ERR_AMOUNT_OUT_TOO_LESS);

        (mint_amount, fee_value)
    }

    public(friend) fun admin_add_liquidity_to_vault<C>(
        _a: &AdminCap,
        vault: &mut Vault<C>,
        deposit: Balance<C>,
    ): (u64, u64) {
        assert!(vault.enabled, ERR_VAULT_DISABLED);
        let deposit_amount = balance::value(&deposit);
        assert!(deposit_amount > 0, ERR_INVALID_DEPOSIT_AMOUNT);

        balance::join(&mut vault.liquidity, deposit);

        (deposit_amount, balance::value(&vault.liquidity))
    }

    public(friend) fun withdraw<C>(
        vault: &mut Vault<C>,
        fee_model: &RebaseFeeModel,
        price: &AggPrice,
        burn_amount: u64,
        min_amount_out: u64,
        lp_supply_amount: u64,
        market_value: Decimal,
        vault_value: Decimal,
        total_vaults_value: Decimal,
        total_weight: Decimal,
        amount_config: Option<VaultAmountConfig>,
    ): (Balance<C>, Decimal) {
        assert!(vault.enabled, ERR_VAULT_DISABLED);
        assert!(burn_amount > 0, ERR_INVALID_BURN_AMOUNT);

        let exchange_rate = decimal::to_rate(
            decimal::div(
                decimal::from_u64(burn_amount),
                decimal::from_u64(lp_supply_amount),
            )
        );
        let withdraw_value = decimal::mul_with_rate(market_value, exchange_rate);
        assert!(
            decimal::le(&withdraw_value, &vault_value),
            ERR_INSUFFICIENT_SUPPLY,
        );

        // handle fee
        let fee_rate = compute_rebase_fee_rate(
            fee_model,
            false,
            decimal::sub(vault_value, withdraw_value),
            decimal::sub(total_vaults_value, withdraw_value),
            vault.weight,
            total_weight,
        );
        let fee_value = decimal::mul_with_rate(withdraw_value, fee_rate);
        withdraw_value = decimal::sub(withdraw_value, fee_value);

        let withdraw_amount = decimal::floor_u64(
            agg_price::value_to_coins(price, withdraw_value)
        );
        assert!(
            withdraw_amount <= balance::value(&vault.liquidity),
            ERR_INSUFFICIENT_LIQUIDITY,
        );

        // check min_amount: vault liquidity after withdraw must be >= min_amount
        if (option::is_some(&amount_config)) {
            let config = *option::borrow(&amount_config);
            if (config.min_amount > 0) {
                let remaining = balance::value(&vault.liquidity) - withdraw_amount;
                assert!(remaining >= config.min_amount, ERR_VAULT_BELOW_MIN_AMOUNT);
            };
        };
        
        let withdraw = balance::split(&mut vault.liquidity, withdraw_amount);
        assert!(
            balance::value(&withdraw) >= min_amount_out,
            ERR_AMOUNT_OUT_TOO_LESS,
        );

        (withdraw, fee_value)
    }

    public(friend) fun swap_in<S>(
        source_vault: &mut Vault<S>,
        model: &RebaseFeeModel,
        source_price: &AggPrice,
        source: Balance<S>,
        source_vault_value: Decimal,
        total_vaults_value: Decimal,
        total_weight: Decimal,
        amount_config: Option<VaultAmountConfig>,
    ): (Decimal, Decimal) {
        assert!(source_vault.enabled, ERR_VAULT_DISABLED);
        let source_amount = balance::value(&source);
        assert!(source_amount > 0, ERR_INVALID_SWAP_AMOUNT);

        // check max_amount: vault liquidity + source must not exceed max_amount
        if (option::is_some(&amount_config)) {
            let config = *option::borrow(&amount_config);
            if (config.max_amount > 0) {
                let current = balance::value(&source_vault.liquidity);
                assert!(current + source_amount <= config.max_amount, ERR_VAULT_EXCEEDS_MAX_AMOUNT);
            };
        };

        balance::join(&mut source_vault.liquidity, source);

        // handle swapping in
        let swap_value = agg_price::coins_to_value(source_price, source_amount);
        let source_fee_rate = compute_rebase_fee_rate(
            model,
            true,
            decimal::add(source_vault_value, swap_value),
            decimal::add(total_vaults_value, swap_value),
            source_vault.weight,
            total_weight,
        );
        let source_fee_value = decimal::mul_with_rate(swap_value, source_fee_rate);

        (
            decimal::sub(swap_value, source_fee_value),
            source_fee_value,
        )
    }

    public(friend) fun swap_out<D>(
        dest_vault: &mut Vault<D>,
        model: &RebaseFeeModel,
        dest_price: &AggPrice,
        min_amount_out: u64,
        swap_value: Decimal,
        dest_vault_value: Decimal,
        total_vaults_value: Decimal,
        total_weight: Decimal,
        amount_config: Option<VaultAmountConfig>,
    ): (Balance<D>, Decimal) {
        assert!(dest_vault.enabled, ERR_VAULT_DISABLED);

        // handle swapping out
        assert!(
            decimal::lt(&swap_value, &dest_vault_value),
            ERR_INSUFFICIENT_SUPPLY,
        );

        let dest_fee_rate = compute_rebase_fee_rate(
            model,
            false,
            decimal::sub(dest_vault_value, swap_value),
            total_vaults_value,
            dest_vault.weight,
            total_weight,
        );
        let dest_fee_value = decimal::mul_with_rate(swap_value, dest_fee_rate);
        swap_value = decimal::sub(swap_value, dest_fee_value);
        
        let dest_amount = decimal::floor_u64(
            agg_price::value_to_coins(dest_price, swap_value)
        );
        assert!(dest_amount >= min_amount_out, ERR_AMOUNT_OUT_TOO_LESS);
        assert!(
            dest_amount < balance::value(&dest_vault.liquidity),
            ERR_INSUFFICIENT_LIQUIDITY,
        );

        // check min_amount: vault liquidity after swap_out must be >= min_amount
        if (option::is_some(&amount_config)) {
            let config = *option::borrow(&amount_config);
            if (config.min_amount > 0) {
                let remaining = balance::value(&dest_vault.liquidity) - dest_amount;
                assert!(remaining >= config.min_amount, ERR_VAULT_BELOW_MIN_AMOUNT);
            };
        };

        (
            balance::split(&mut dest_vault.liquidity, dest_amount),
            dest_fee_value,
        )
    }

    public(friend) fun open_position_v2_1<C>(
        vault: &mut Vault<C>,
        symbol: &mut Symbol,
        fee_config: &FeeConfig,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        position_config: &PositionConfig,
        collateral_price: &AggPrice,
        index_price: &AggPrice,
        collateral: &mut Balance<C>,
        collateral_price_threshold: Decimal,
        referral_rate: Rate,
        scard_rebate_rate: Option<Rate>,
        long: bool,
        open_amount: u64,
        reserve_amount: u64,
        lp_supply_amount: Decimal,
        timestamp: u64,
        referrer: address,
        oi_funding_enabled: bool,
    ): OpenPositionResultV2<C> {
        // Pool errors are no need to be catched
        assert!(vault.enabled, ERR_VAULT_DISABLED);
        assert!(symbol.open_enabled, ERR_OPEN_DISABLED);
        assert!(
            object::id(reserving_fee_model) == vault.reserving_fee_model,
            ERR_MISMATCHED_RESERVING_FEE_MODEL,
        );
        assert!(
            object::id(funding_fee_model) == symbol.funding_fee_model,
            ERR_MISMATCHED_FUNDING_FEE_MODEL,
        );
        assert!(
            vec_set::contains(
                &symbol.supported_collaterals,
                &type_name::get<C>(),
            ),
            ERR_COLLATERAL_NOT_SUPPORTED,
        );
        assert!(
            balance::value(&vault.liquidity) > reserve_amount,
            ERR_INSUFFICIENT_LIQUIDITY,
        );

        // refresh vault
        refresh_vault(vault, reserving_fee_model, timestamp);

        if (!oi_funding_enabled) {
            // refresh symbol
            let delta_size = symbol_delta_size(symbol, index_price, long);
            refresh_symbol(
                symbol,
                funding_fee_model,
                delta_size,
                lp_supply_amount,
                timestamp,
            );
        };

        // open position
        let result = position::open_position_v1(
            position_config,
            collateral_price,
            index_price,
            &mut vault.liquidity,
            collateral,
            collateral_price_threshold,
            open_amount,
            reserve_amount,
            vault.acc_reserving_rate,
            symbol.acc_funding_rate,
            timestamp,
        );

        let (position, open_fee, open_fee_amount_dec) =
            position::unwrap_open_position_result(result);
        let open_fee_amount = balance::value(&open_fee);

        // compute rebate
        let referral_rebate_amount: u64 = decimal::floor_u64(decimal::mul_with_rate(open_fee_amount_dec, referral_rate));
        let fee_rebate_amount: u64 = decimal::floor_u64(decimal::mul_with_rate(open_fee_amount_dec, fee::get_fee_rate(fee_config)));
        let scard_rebate_amount: u64 = if (option::is_some(&scard_rebate_rate)) {
            decimal::floor_u64(
                decimal::mul_with_rate(
                    open_fee_amount_dec,
                    *option::borrow<Rate>(&scard_rebate_rate),
                )
            )
        } else {
            0
        };

        // update vault
        vault.reserved_amount = vault.reserved_amount + reserve_amount;
        let liquidity_amount = balance::join(&mut vault.liquidity, open_fee);
        let rebate_amount = referral_rebate_amount + fee_rebate_amount + scard_rebate_amount;
        assert!(
            liquidity_amount > rebate_amount,
            ERR_INSUFFICIENT_LIQUIDITY,
        );
        let referral_rebate = balance::split(&mut vault.liquidity, referral_rebate_amount);
        let fee_rebate = balance::split(&mut vault.liquidity, fee_rebate_amount);
        let scard_rebate = balance::split(&mut vault.liquidity, scard_rebate_amount);

        // update symbol
        symbol.opening_size = decimal::add(
            symbol.opening_size,
            position::position_size(&position),
        );
        symbol.opening_amount = symbol.opening_amount + open_amount;

        let collateral_amount = position::collateral_amount(&position);
        OpenPositionResultV2 {
            position,
            rebate: referral_rebate,
            treasury_fee: fee_rebate,
            scard_rebate,
            event: OpenPositionSuccessEventV2 {
                position_config: *position_config,
                collateral_price: agg_price::price_of(collateral_price),
                index_price: agg_price::price_of(index_price),
                open_amount,
                open_fee_amount,
                reserve_amount,
                collateral_amount,
                rebate_amount: referral_rebate_amount,
                treasury_fee_amount: fee_rebate_amount,
                scard_rebate_amount,
                referrer,
            },
        }
    }

    // Returns (position, referral_rebate, treasury_fee, scard_rebate, event).
    // Order matches unwrap_decrease_position_result_v2 so callers can use
    // the same positional destructuring for both open and close paths.
    public(friend) fun unwrap_open_position_result_v2<C>(res: OpenPositionResultV2<C>): (
        Position<C>,
        Balance<C>,
        Balance<C>,
        Balance<C>,
        OpenPositionSuccessEventV2,
    ) {
        let OpenPositionResultV2 {
            position,
            rebate,
            scard_rebate,
            treasury_fee,
            event,
        } = res;

        (position, rebate, treasury_fee, scard_rebate, event)
    }

   public(friend) fun decrease_position_v2_1<C>(
        vault: &mut Vault<C>,
        symbol: &mut Symbol,
        fee_config: &FeeConfig,
        position: &mut Position<C>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_price: &AggPrice,
        index_price: &AggPrice,
        collateral_price_threshold: Decimal,
        referral_rate: Rate,
        scard_rebate_rate: Option<Rate>,
        long: bool,
        decrease_amount: u64,
        lp_supply_amount: Decimal,
        instant_exit_fee_config: &PositionInstantExitFeeConfig,
        timestamp: u64,
        referrer: address,
        oi_funding_enabled: bool,
    ): DecreasePositionResultV2<C> {
        // Pool errors are no need to be catched
        assert!(vault.enabled, ERR_VAULT_DISABLED);
        assert!(symbol.decrease_enabled, ERR_DECREASE_DISABLED);
        assert!(
            object::id(reserving_fee_model) == vault.reserving_fee_model,
            ERR_MISMATCHED_RESERVING_FEE_MODEL,
        );
        assert!(
            object::id(funding_fee_model) == symbol.funding_fee_model,
            ERR_MISMATCHED_FUNDING_FEE_MODEL,
        );

        // refresh vault
        refresh_vault(vault, reserving_fee_model, timestamp);

        if (!oi_funding_enabled) {
            // refresh symbol
            let delta_size = symbol_delta_size(symbol, index_price, long);
            refresh_symbol(
                symbol,
                funding_fee_model,
                delta_size,
                lp_supply_amount,
                timestamp,
            );
        };

        // decrease position with instant exit fee support
        let result = position::decrease_position_v2(
            position,
            collateral_price,
            index_price,
            collateral_price_threshold,
            long,
            decrease_amount,
            vault.acc_reserving_rate,
            symbol.acc_funding_rate,
            instant_exit_fee_config,
            timestamp,
        );

        let (
            closed,
            has_profit,
            settled_amount,
            decreased_reserved_amount,
            decrease_size,
            reserving_fee_amount,
            decrease_fee_value,
            reserving_fee_value,
            funding_fee_value,
            instant_exit_fee_value,
            instant_exit_fee_tier,
            to_vault,
            to_trader,
        ) = position::unwrap_decrease_position_result_v2(result);

        // compute rebate
        let referral_rebate_value = decimal::mul_with_rate(decrease_fee_value, referral_rate);
        let referral_rebate_amount: u64 = decimal::floor_u64(
            agg_price::value_to_coins(collateral_price, referral_rebate_value)
        );

        // compute scard rebate
        let scard_rebate_value = if (option::is_some(&scard_rebate_rate)) {
            decimal::mul_with_rate(decrease_fee_value, *option::borrow<Rate>(&scard_rebate_rate))
        } else {
            decimal::zero()
        };
        let scard_rebate_amount: u64 = decimal::floor_u64(
            agg_price::value_to_coins(collateral_price, scard_rebate_value)
        );

        // compute treasury fee amount
        let fee_rate = fee::get_fee_rate(fee_config);
        let treasury_fee_value = decimal::mul_with_rate(decrease_fee_value, fee_rate);
        let treasury_fee_amount: u64 = decimal::floor_u64(
            agg_price::value_to_coins(collateral_price, treasury_fee_value)
        );

        let rebate_value = decimal::add(
            referral_rebate_value,
            decimal::add(
                treasury_fee_value,
                scard_rebate_value,
            )
        );
        let rebate_amount = treasury_fee_amount + referral_rebate_amount + scard_rebate_amount;

        // update vault
        vault.reserved_amount = vault.reserved_amount - decreased_reserved_amount;
        vault.unrealised_reserving_fee_amount = decimal::sub(
            vault.unrealised_reserving_fee_amount,
            reserving_fee_amount,
        );
        let liquidity_amount = balance::join(&mut vault.liquidity, to_vault);
        assert!(
            liquidity_amount > rebate_amount,
            ERR_INSUFFICIENT_LIQUIDITY,
        );
        let referral_rebate = balance::split(&mut vault.liquidity, referral_rebate_amount);
        let fee_rebate = balance::split(&mut vault.liquidity, treasury_fee_amount);
        let scard_rebate = balance::split(&mut vault.liquidity, scard_rebate_amount);

        // update symbol
        symbol.opening_size = decimal::sub(symbol.opening_size, decrease_size);
        symbol.opening_amount = symbol.opening_amount - decrease_amount;
        symbol.unrealised_funding_fee_value = sdecimal::sub(
            symbol.unrealised_funding_fee_value,
            funding_fee_value,
        );
        let delta_realised_pnl = sdecimal::sub_with_decimal(
            sdecimal::from_decimal(
                !has_profit,
                agg_price::coins_to_value(collateral_price, settled_amount),
            ),
            // exclude: decrease fee - rebate + reserving fee + instant exit fee
            decimal::add(
                decimal::add(
                    decimal::sub(decrease_fee_value, rebate_value),
                    reserving_fee_value,
                ),
                instant_exit_fee_value,
            ),
        );
        symbol.realised_pnl = sdecimal::add(symbol.realised_pnl, delta_realised_pnl);

        DecreasePositionResultV2 {
            to_trader,
            rebate: referral_rebate,
            scard_rebate,
            treasury_fee: fee_rebate,
            event: DecreasePositionSuccessEventV2 {
                collateral_price: agg_price::price_of(collateral_price),
                index_price: agg_price::price_of(index_price),
                decrease_amount,
                decrease_fee_value,
                reserving_fee_value,
                funding_fee_value,
                instant_exit_fee_value,
                instant_exit_fee_tier,
                delta_realised_pnl,
                closed,
                has_profit,
                settled_amount,
                referral_rebate_amount,
                treasury_fee_amount,
                scard_rebate_amount,
                referrer,
            },
        }
    }

    // New function with loss protection vault support
    public(friend) fun decrease_position_v2_1_with_loss_protection<C>(
        vault: &mut Vault<C>,
        symbol: &mut Symbol,
        treasury_fee_rate: Rate,
        position: &mut Position<C>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_price: &AggPrice,
        index_price: &AggPrice,
        collateral_price_threshold: Decimal,
        referral_rate: Rate,
        scard_rebate_rate: Option<Rate>,
        long: bool,
        decrease_amount: u64,
        lp_supply_amount: Decimal,
        instant_exit_fee_config: &PositionInstantExitFeeConfig,
        timestamp: u64,
        referrer: address,
        oi_funding_enabled: bool,
        loss_protection_vault: &mut LossProtectionVault<C>,
        loss_percentage: Rate,
    ): DecreasePositionResultV2<C> {
        // Pool errors are no need to be catched
        assert!(vault.enabled, ERR_VAULT_DISABLED);
        assert!(symbol.decrease_enabled, ERR_DECREASE_DISABLED);
        assert!(
            object::id(reserving_fee_model) == vault.reserving_fee_model,
            ERR_MISMATCHED_RESERVING_FEE_MODEL,
        );
        assert!(
            object::id(funding_fee_model) == symbol.funding_fee_model,
            ERR_MISMATCHED_FUNDING_FEE_MODEL,
        );

        // refresh vault
        refresh_vault(vault, reserving_fee_model, timestamp);

        if (!oi_funding_enabled) {
            // refresh symbol
            let delta_size = symbol_delta_size(symbol, index_price, long);
            refresh_symbol(
                symbol,
                funding_fee_model,
                delta_size,
                lp_supply_amount,
                timestamp,
            );
        };

        // decrease position with instant exit fee support
        let result = position::decrease_position_v2(
            position,
            collateral_price,
            index_price,
            collateral_price_threshold,
            long,
            decrease_amount,
            vault.acc_reserving_rate,
            symbol.acc_funding_rate,
            instant_exit_fee_config,
            timestamp,
        );

        let (
            closed,
            has_profit,
            settled_amount,
            decreased_reserved_amount,
            decrease_size,
            reserving_fee_amount,
            decrease_fee_value,
            reserving_fee_value,
            funding_fee_value,
            instant_exit_fee_value,
            instant_exit_fee_tier,
            to_vault,
            to_trader,
        ) = position::unwrap_decrease_position_result_v2(result);

        // compute rebate
        let referral_rebate_value = decimal::mul_with_rate(decrease_fee_value, referral_rate);
        let referral_rebate_amount: u64 = decimal::floor_u64(
            agg_price::value_to_coins(collateral_price, referral_rebate_value)
        );

        // compute scard rebate
        let scard_rebate_value = if (option::is_some(&scard_rebate_rate)) {
            decimal::mul_with_rate(decrease_fee_value, *option::borrow<Rate>(&scard_rebate_rate))
        } else {
            decimal::zero()
        };
        let scard_rebate_amount: u64 = decimal::floor_u64(
            agg_price::value_to_coins(collateral_price, scard_rebate_value)
        );

        // compute treasury fee amount
        let treasury_fee_value = decimal::mul_with_rate(decrease_fee_value, treasury_fee_rate);
        let treasury_fee_amount: u64 = decimal::floor_u64(
            agg_price::value_to_coins(collateral_price, treasury_fee_value)
        );

        let rebate_value = decimal::add(
            referral_rebate_value,
            decimal::add(
                treasury_fee_value,
                scard_rebate_value,
            )
        );
        let rebate_amount = treasury_fee_amount + referral_rebate_amount + scard_rebate_amount;

        // Handle loss protection vault logic
        let final_to_trader = to_trader;
        if (has_profit) {
            // When trader wins (pool loses): use loss protection vault to cover the loss
            // Only cover settled_amount, not the full to_trader (which may include additional collateral when closed)
            let loss_protection_available = loss_protection_vault_value(loss_protection_vault);
            let from_loss_protection_vault_amount = if (loss_protection_available > 0 && settled_amount > 0) {
                let amount_from_loss_protection = if (loss_protection_available >= settled_amount) {
                    settled_amount
                } else {
                    loss_protection_available
                };
                // Safety check: ensure to_trader has enough balance to split
                let to_trader_value = balance::value(&final_to_trader);
                let actual_amount_from_loss_protection = if (amount_from_loss_protection > to_trader_value) {
                    to_trader_value
                } else {
                    amount_from_loss_protection
                };
                if (actual_amount_from_loss_protection > 0) {
                    let loss_protection_payout = withdraw_from_loss_protection_vault(loss_protection_vault, actual_amount_from_loss_protection);
                    // Split the covered amount from final_to_trader and return to vault (liquidity)
                    // This represents the amount that should have come from reserved (up to settled_amount),
                    // which we're replacing with loss protection. This preserves the reserved amount.
                    let covered_from_reserved = balance::split(&mut final_to_trader, actual_amount_from_loss_protection);
                    balance::join(&mut to_vault, covered_from_reserved);
                    // Replace with loss protection payout (which has exactly actual_amount_from_loss_protection)
                    balance::join(&mut final_to_trader, loss_protection_payout);
                    actual_amount_from_loss_protection
                } else {
                    0
                }
            } else {
                0
            };
            // Emit event for withdrawal from loss protection vault
            if (from_loss_protection_vault_amount > 0) {
                event::emit(LossProtectionVaultChangeEvent<C> {
                    to_loss_protection_vault_amount: 0,
                    from_loss_protection_vault_amount,
                });
            };
        } else {
            // When trader loses (pool wins): send percentage of profit to loss protection vault
            let to_vault_value = balance::value(&to_vault);
            let loss_protection_amount = decimal::floor_u64(
                decimal::mul_with_rate(
                    decimal::from_u64(settled_amount),
                    loss_percentage,
                )
            );
            // Only take what's available in to_vault, capped at loss_protection_amount
            let actual_loss_protection_amount = if (loss_protection_amount > to_vault_value) {
                to_vault_value
            } else {
                loss_protection_amount
            };
            if (actual_loss_protection_amount > 0) {
                let loss_protection_balance = balance::split(&mut to_vault, actual_loss_protection_amount);
                deposit_to_loss_protection_vault(loss_protection_vault, loss_protection_balance);
                // Emit event for deposit to loss protection vault
                event::emit(LossProtectionVaultChangeEvent<C> {
                    to_loss_protection_vault_amount: actual_loss_protection_amount,
                    from_loss_protection_vault_amount: 0,
                });
            };
        };

        // update vault
        vault.reserved_amount = vault.reserved_amount - decreased_reserved_amount;
        vault.unrealised_reserving_fee_amount = decimal::sub(
            vault.unrealised_reserving_fee_amount,
            reserving_fee_amount,
        );
        let liquidity_amount = balance::join(&mut vault.liquidity, to_vault);
        assert!(
            liquidity_amount > rebate_amount,
            ERR_INSUFFICIENT_LIQUIDITY,
        );
        let referral_rebate = balance::split(&mut vault.liquidity, referral_rebate_amount);
        let fee_rebate = balance::split(&mut vault.liquidity, treasury_fee_amount);
        let scard_rebate = balance::split(&mut vault.liquidity, scard_rebate_amount);

        // update symbol
        symbol.opening_size = decimal::sub(symbol.opening_size, decrease_size);
        symbol.opening_amount = symbol.opening_amount - decrease_amount;
        symbol.unrealised_funding_fee_value = sdecimal::sub(
            symbol.unrealised_funding_fee_value,
            funding_fee_value,
        );
        let delta_realised_pnl = sdecimal::sub_with_decimal(
            sdecimal::from_decimal(
                !has_profit,
                agg_price::coins_to_value(collateral_price, settled_amount),
            ),
            // exclude: decrease fee - rebate + reserving fee + instant exit fee
            decimal::add(
                decimal::add(
                    decimal::sub(decrease_fee_value, rebate_value),
                    reserving_fee_value,
                ),
                instant_exit_fee_value,
            ),
        );
        symbol.realised_pnl = sdecimal::add(symbol.realised_pnl, delta_realised_pnl);

        DecreasePositionResultV2 {
            to_trader: final_to_trader,
            rebate: referral_rebate,
            scard_rebate,
            treasury_fee: fee_rebate,
            event: DecreasePositionSuccessEventV2 {
                collateral_price: agg_price::price_of(collateral_price),
                index_price: agg_price::price_of(index_price),
                decrease_amount,
                decrease_fee_value,
                reserving_fee_value,
                funding_fee_value,
                instant_exit_fee_value,
                instant_exit_fee_tier,
                delta_realised_pnl,
                closed,
                has_profit,
                settled_amount,
                referral_rebate_amount,
                treasury_fee_amount,
                scard_rebate_amount,
                referrer,
            },
        }
    }

    public(friend) fun unwrap_decrease_position_result_v2<C>(res: DecreasePositionResultV2<C>): (
        Balance<C>,
        Balance<C>,
        Balance<C>,
        Balance<C>,
        DecreasePositionSuccessEventV2,
    ) {
        let DecreasePositionResultV2 {
            to_trader,
            rebate,
            scard_rebate,
            treasury_fee,
            event,
        } = res;

        (to_trader, rebate, treasury_fee, scard_rebate, event)
    }

    public(friend) fun decrease_reserved_from_position<C>(
        vault: &mut Vault<C>,
        position: &mut Position<C>,
        reserving_fee_model: &ReservingFeeModel,
        decrease_amount: u64,
        timestamp: u64,
    ): DecreaseReservedFromPositionEvent {
        assert!(
            object::id(reserving_fee_model) == vault.reserving_fee_model,
            ERR_MISMATCHED_RESERVING_FEE_MODEL,
        );

        // refresh vault
        refresh_vault(vault, reserving_fee_model, timestamp);

        let decreased_reserved = position::decrease_reserved_from_position(
            position,
            decrease_amount,
            vault.acc_reserving_rate,
        );

        // update vault
        vault.reserved_amount = vault.reserved_amount - decrease_amount;
        let _ = balance::join(&mut vault.liquidity, decreased_reserved);

        DecreaseReservedFromPositionEvent { decrease_amount }
    }

    public(friend) fun pledge_in_position<C>(
        position: &mut Position<C>,
        pledge: Balance<C>,
    ): PledgeInPositionEvent {
        let pledge_amount = balance::value(&pledge);
        position::pledge_in_position(position, pledge);

        // there is no need to refresh vault and symbol here

        PledgeInPositionEvent { pledge_amount }
    }

    public(friend) fun redeem_from_position_v1<C>(
        vault: &mut Vault<C>,
        symbol: &mut Symbol,
        position: &mut Position<C>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_price: &AggPrice,
        index_price: &AggPrice,
        long: bool,
        redeem_amount: u64,
        lp_supply_amount: Decimal,
        timestamp: u64,
        oi_funding_enabled: bool,
    ): (Balance<C>, RedeemFromPositionEvent) {
        assert!(
            object::id(reserving_fee_model) == vault.reserving_fee_model,
            ERR_MISMATCHED_RESERVING_FEE_MODEL,
        );
        assert!(
            object::id(funding_fee_model) == symbol.funding_fee_model,
            ERR_MISMATCHED_FUNDING_FEE_MODEL,
        );

        // refresh vault
        refresh_vault(vault, reserving_fee_model, timestamp);

        if (!oi_funding_enabled) {
            // refresh symbol
            let delta_size = symbol_delta_size(symbol, index_price, long);
            refresh_symbol(
                symbol,
                funding_fee_model,
                delta_size,
                lp_supply_amount,
                timestamp,
            );
        };

        // redeem
        let redeem = position::redeem_from_position(
            position,
            collateral_price,
            index_price,
            long,
            redeem_amount,
            vault.acc_reserving_rate,
            symbol.acc_funding_rate,
            timestamp,
        );

        let event = RedeemFromPositionEvent {
            collateral_price: agg_price::price_of(collateral_price),
            index_price: agg_price::price_of(index_price),
            redeem_amount,    
        };

        (redeem, event)
    }

    public(friend) fun liquidate_position_v1_2<C>(
        vault: &mut Vault<C>,
        symbol: &mut Symbol,
        position: &mut Position<C>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_price: &AggPrice,
        index_price: &AggPrice,
        long: bool,
        lp_supply_amount: Decimal,
        timestamp: u64,
        liquidator: address,
        oi_funding_enabled: bool,
        liquidation_fee_rate: Rate,
        fee_collector: address,
    ): (Balance<C>, Balance<C>, LiquidatePositionEventV1_1) {
        assert!(vault.enabled, ERR_VAULT_DISABLED);
        assert!(symbol.liquidate_enabled, ERR_LIQUIDATE_DISABLED);
        assert!(
            object::id(reserving_fee_model) == vault.reserving_fee_model,
            ERR_MISMATCHED_RESERVING_FEE_MODEL,
        );
        assert!(
            object::id(funding_fee_model) == symbol.funding_fee_model,
            ERR_MISMATCHED_FUNDING_FEE_MODEL,
        );

        // refresh vault
        refresh_vault(vault, reserving_fee_model, timestamp);

        if (!oi_funding_enabled) {
            // refresh symbol
            let delta_size = symbol_delta_size(symbol, index_price, long);
            refresh_symbol(
                symbol,
                funding_fee_model,
                delta_size,
                lp_supply_amount,
                timestamp,
            );
        };

        let (
            liquidator_bonus_amount,
            trader_loss_amount,
            position_amount,
            reserved_amount,
            position_size,
            reserving_fee_amount,
            reserving_fee_value,
            funding_fee_value,
            liquidation_fee_amount,
            liquidation_fee_value,
            to_vault,
            to_fee_collector,
            to_liquidator,
        ) = position::liquidate_position(
            position,
            collateral_price,
            index_price,
            long,
            vault.acc_reserving_rate,
            symbol.acc_funding_rate,
            liquidation_fee_rate,
        );

        // emit liquidation fee event if fee was charged
        if (liquidation_fee_amount > 0) {
            event::emit(LiquidationFeeEvent {
                liquidation_fee_amount,
                liquidation_fee_value,
                fee_collector,
            });
        };

        // update vault
        vault.reserved_amount = vault.reserved_amount - reserved_amount;
        vault.unrealised_reserving_fee_amount = decimal::sub(
            vault.unrealised_reserving_fee_amount,
            reserving_fee_amount,
        );
        let _ = balance::join(&mut vault.liquidity, to_vault);

        // update symbol
        symbol.opening_size = decimal::sub(symbol.opening_size, position_size);
        symbol.opening_amount = symbol.opening_amount - position_amount;
        symbol.unrealised_funding_fee_value = sdecimal::sub(
            symbol.unrealised_funding_fee_value,
            funding_fee_value,
        );
        let delta_realised_pnl = sdecimal::sub_with_decimal(
            sdecimal::from_decimal(
                true,
                agg_price::coins_to_value(
                    collateral_price,
                    trader_loss_amount,
                ),
            ),
            // exclude reserving fee
            reserving_fee_value,
        );
        symbol.realised_pnl = sdecimal::add(symbol.realised_pnl, delta_realised_pnl);

        let event = LiquidatePositionEventV1_1 {
            liquidator,
            collateral_price: agg_price::price_of(collateral_price),
            index_price: agg_price::price_of(index_price),
            position_size,
            reserving_fee_value,
            funding_fee_value,
            delta_realised_pnl,
            loss_amount: trader_loss_amount,
            liquidator_bonus_amount,
        };

        (to_liquidator, to_fee_collector, event)
    }

    // New function with loss protection vault support
    public(friend) fun liquidate_position_v1_2_with_loss_protection<C>(
        vault: &mut Vault<C>,
        symbol: &mut Symbol,
        position: &mut Position<C>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_price: &AggPrice,
        index_price: &AggPrice,
        long: bool,
        lp_supply_amount: Decimal,
        timestamp: u64,
        liquidator: address,
        oi_funding_enabled: bool,
        loss_protection_vault: &mut LossProtectionVault<C>,
        liquidation_percentage: Rate,
        liquidation_fee_rate: Rate,
        fee_collector: address,
    ): (Balance<C>, Balance<C>, LiquidatePositionEventV1_1) {
        assert!(vault.enabled, ERR_VAULT_DISABLED);
        assert!(symbol.liquidate_enabled, ERR_LIQUIDATE_DISABLED);
        assert!(
            object::id(reserving_fee_model) == vault.reserving_fee_model,
            ERR_MISMATCHED_RESERVING_FEE_MODEL,
        );
        assert!(
            object::id(funding_fee_model) == symbol.funding_fee_model,
            ERR_MISMATCHED_FUNDING_FEE_MODEL,
        );

        // refresh vault
        refresh_vault(vault, reserving_fee_model, timestamp);

        if (!oi_funding_enabled) {
            // refresh symbol
            let delta_size = symbol_delta_size(symbol, index_price, long);
            refresh_symbol(
                symbol,
                funding_fee_model,
                delta_size,
                lp_supply_amount,
                timestamp,
            );
        };

        let (
            liquidator_bonus_amount,
            trader_loss_amount,
            position_amount,
            reserved_amount,
            position_size,
            reserving_fee_amount,
            reserving_fee_value,
            funding_fee_value,
            liquidation_fee_amount,
            liquidation_fee_value,
            to_vault,
            to_fee_collector,
            to_liquidator,
        ) = position::liquidate_position(
            position,
            collateral_price,
            index_price,
            long,
            vault.acc_reserving_rate,
            symbol.acc_funding_rate,
            liquidation_fee_rate,
        );

        // emit liquidation fee event if fee was charged
        if (liquidation_fee_amount > 0) {
            event::emit(LiquidationFeeEvent {
                liquidation_fee_amount,
                liquidation_fee_value,
                fee_collector,
            });
        };

        // update vault
        vault.reserved_amount = vault.reserved_amount - reserved_amount;
        vault.unrealised_reserving_fee_amount = decimal::sub(
            vault.unrealised_reserving_fee_amount,
            reserving_fee_amount,
        );

        // Handle loss protection vault: split percentage of trader_loss_amount to loss protection vault
        // Calculate percentage of the trader's loss (full collateral amount)
        let loss_protection_amount = decimal::floor_u64(
            decimal::mul_with_rate(
                decimal::from_u64(trader_loss_amount),
                liquidation_percentage,
            )
        );
        // Check that we have enough in to_vault to split (to_vault = reserved + remaining collateral after bonus)
        let to_vault_value = balance::value(&to_vault);
        let actual_loss_protection_amount = if (loss_protection_amount > to_vault_value) {
            to_vault_value
        } else {
            loss_protection_amount
        };
        if (actual_loss_protection_amount > 0) {
            let loss_protection_balance = balance::split(&mut to_vault, actual_loss_protection_amount);
            deposit_to_loss_protection_vault(loss_protection_vault, loss_protection_balance);
            // Emit event for deposit to loss protection vault
            event::emit(LossProtectionVaultChangeEvent<C> {
                to_loss_protection_vault_amount: actual_loss_protection_amount,
                from_loss_protection_vault_amount: 0,
            });
        };

        let _ = balance::join(&mut vault.liquidity, to_vault);

        // update symbol
        symbol.opening_size = decimal::sub(symbol.opening_size, position_size);
        symbol.opening_amount = symbol.opening_amount - position_amount;
        symbol.unrealised_funding_fee_value = sdecimal::sub(
            symbol.unrealised_funding_fee_value,
            funding_fee_value,
        );
        let delta_realised_pnl = sdecimal::sub_with_decimal(
            sdecimal::from_decimal(
                true,
                agg_price::coins_to_value(
                    collateral_price,
                    trader_loss_amount,
                ),
            ),
            // exclude reserving fee
            reserving_fee_value,
        );
        symbol.realised_pnl = sdecimal::add(symbol.realised_pnl, delta_realised_pnl);

        let event = LiquidatePositionEventV1_1 {
            liquidator,
            collateral_price: agg_price::price_of(collateral_price),
            index_price: agg_price::price_of(index_price),
            position_size,
            reserving_fee_value,
            funding_fee_value,
            delta_realised_pnl,
            loss_amount: trader_loss_amount,
            liquidator_bonus_amount,
        };

        (to_liquidator, to_fee_collector, event)
    }

    public(friend) fun valuate_vault<C>(
        vault: &mut Vault<C>,
        reserving_fee_model: &ReservingFeeModel,
        price: &AggPrice,
        timestamp: u64,
    ): Decimal {
        assert!(vault.enabled, ERR_VAULT_DISABLED);
        assert!(
            object::id(reserving_fee_model) == vault.reserving_fee_model,
            ERR_MISMATCHED_RESERVING_FEE_MODEL,
        );

        refresh_vault(vault, reserving_fee_model, timestamp);
        agg_price::coins_to_value(
            price,
            decimal::floor_u64(vault_supply_amount(vault)),
        )
    }

    public(friend) fun valuate_symbol(
        symbol: &mut Symbol,
        funding_fee_model: &FundingFeeModel,
        price: &AggPrice,
        long: bool,
        lp_supply_amount: Decimal,
        timestamp: u64,
    ): SDecimal {
        assert!(
            object::id(funding_fee_model) == symbol.funding_fee_model,
            ERR_MISMATCHED_FUNDING_FEE_MODEL,
        );

        let delta_size = symbol_delta_size(symbol, price, long);
        refresh_symbol(
            symbol,
            funding_fee_model,
            delta_size,
            lp_supply_amount,
            timestamp,
        );
        symbol.unrealised_funding_fee_value
    }

    // === public read functions ===

    public fun vault_enabled<C>(vault: &Vault<C>): bool {
        vault.enabled
    }

    public fun vault_weight<C>(vault: &Vault<C>): Decimal {
        vault.weight
    }

    public fun vault_reserving_fee_model<C>(vault: &Vault<C>): &ID {
        &vault.reserving_fee_model
    }

    public fun vault_price_config<C>(vault: &Vault<C>): &AggPriceConfig {
        &vault.price_config
    }

    public fun vault_liquidity_amount<C>(vault: &Vault<C>): u64 {
        balance::value(&vault.liquidity)
    }

    public fun vault_reserved_amount<C>(vault: &Vault<C>): u64 {
        vault.reserved_amount
    }

    public fun vault_utilization<C>(vault: &Vault<C>): Rate {
        let supply_amount = vault_supply_amount(vault);
        if (decimal::is_zero(&supply_amount)) {
            rate::zero()
        } else {
            decimal::to_rate(
                decimal::div(
                    decimal::from_u64(vault.reserved_amount),
                    supply_amount,
                )
            )
        }
    }

    public fun vault_supply_amount<C>(vault: &Vault<C>): Decimal {
        // liquidity_amount + reserved_amount + unrealised_reserving_fee_amount
        decimal::add(
            decimal::from_u64(
                balance::value(&vault.liquidity) + vault.reserved_amount
            ),
            vault.unrealised_reserving_fee_amount,
        )
    }

    public fun vault_delta_reserving_rate<C>(
        vault: &Vault<C>,
        reserving_fee_model: &ReservingFeeModel,
        timestamp: u64,
    ): Rate {
        if (vault.last_update > 0 && vault.reserved_amount > 0) {
            let elapsed = timestamp - vault.last_update;
            if (elapsed > 0) {
                return model::compute_reserving_fee_rate(
                    reserving_fee_model,
                    vault_utilization(vault),
                    elapsed,
                )
            }
        };
        rate::zero()
    }

    public fun vault_acc_reserving_rate<C>(
        vault: &Vault<C>,
        delta_rate: Rate,
    ): Rate {
        rate::add(vault.acc_reserving_rate, delta_rate)
    }

    public fun vault_unrealised_reserving_fee_amount<C>(
        vault: &Vault<C>,
        delta_rate: Rate,
    ): Decimal {
        decimal::add(
            vault.unrealised_reserving_fee_amount,
            decimal::mul_with_rate(
                decimal::from_u64(vault.reserved_amount),
                delta_rate,
            ),
        )
    }

    public fun symbol_last_update(symbol: &Symbol): u64 {
        symbol.last_update
    }

    public fun symbol_open_enabled(symbol: &Symbol): bool {
        symbol.open_enabled
    }

    public fun symbol_decrease_enabled(symbol: &Symbol): bool {
        symbol.decrease_enabled
    }

    public fun symbol_liquidate_enabled(symbol: &Symbol): bool {
        symbol.liquidate_enabled
    }

    public fun symbol_supported_collaterals(symbol: &Symbol): &VecSet<TypeName> {
        &symbol.supported_collaterals
    }

    public fun symbol_funding_fee_model(symbol: &Symbol): &ID {
        &symbol.funding_fee_model
    }

    public fun symbol_price_config(symbol: &Symbol): &AggPriceConfig {
        &symbol.price_config
    }

    public fun symbol_opening_amount(symbol: &Symbol): u64 {
        symbol.opening_amount
    }

    public fun symbol_opening_size(symbol: &Symbol): Decimal {
        symbol.opening_size
    }

    public fun symbol_pnl_per_lp(
        symbol: &Symbol,
        delta_size: SDecimal,
        lp_supply_amount: Decimal,
    ): SDecimal {
        let pnl = sdecimal::add(
            sdecimal::add(
                symbol.realised_pnl,
                symbol.unrealised_funding_fee_value,
            ),
            delta_size,
        );
        sdecimal::div_by_decimal(pnl, lp_supply_amount)
    }

    public fun symbol_delta_funding_rate(
        symbol: &Symbol,
        funding_fee_model: &FundingFeeModel,
        delta_size: SDecimal,
        lp_supply_amount: Decimal,
        timestamp: u64,
    ): SRate {
        if (symbol.last_update > 0) {
            let elapsed = timestamp - symbol.last_update;
            if (elapsed > 0) {
                return model::compute_funding_fee_rate(
                    funding_fee_model,
                    symbol_pnl_per_lp(symbol, delta_size, lp_supply_amount),
                    elapsed,
                )
            }
        };
        srate::zero()
    }

    public fun symbol_acc_funding_rate(
        symbol: &Symbol,
        delta_rate: SRate,
    ): SRate {
        srate::add(symbol.acc_funding_rate, delta_rate)
    }

    public fun symbol_unrealised_funding_fee_value(
        symbol: &Symbol,
        delta_rate: SRate,    
    ): SDecimal {
        sdecimal::add(
            symbol.unrealised_funding_fee_value,
            sdecimal::from_decimal(
                srate::is_positive(&delta_rate),
                decimal::mul_with_rate(
                    symbol.opening_size,
                    srate::value(&delta_rate),
                ),
            ),
        )
    }

    public fun symbol_delta_size(
        symbol: &Symbol,
        price: &AggPrice,
        long: bool,
    ): SDecimal {
        let latest_size = agg_price::coins_to_value(
            price,
            symbol.opening_amount,
        );
        let cmp = decimal::gt(&latest_size, &symbol.opening_size);
        let (is_positive, value) = if (cmp) {
            (!long, decimal::sub(latest_size, symbol.opening_size))
        } else {
            (long, decimal::sub(symbol.opening_size, latest_size))
        };

        sdecimal::from_decimal(is_positive, value)
    }

    public fun compute_rebase_fee_rate(
        model: &RebaseFeeModel,
        increase: bool,
        vault_value: Decimal,
        total_vaults_value: Decimal,
        vault_weight: Decimal,
        total_vaults_weight: Decimal,
    ): Rate {
        if (decimal::eq(&vault_value, &total_vaults_value)) {
            // first deposit or withdraw all should be zero fee
            rate::zero()
        } else {
            let ratio = decimal::to_rate(
                decimal::div(vault_value, total_vaults_value)
            );
            let target_ratio = decimal::to_rate(
                decimal::div(vault_weight, total_vaults_weight)
            );

            model::compute_rebase_fee_rate(model, increase, ratio, target_ratio)
        }
    }

    // Use when OI funding has already been applied to the symbol at `timestamp`.
    // This avoids refreshing normal funding again in the same block to prevent double accrual.
    public(friend) fun valuate_symbol_after_oi_funding_update(
        symbol: &Symbol,
    ): SDecimal {
        // simply returns current unrealised funding fee value without refreshing
        symbol.unrealised_funding_fee_value
    }
}
