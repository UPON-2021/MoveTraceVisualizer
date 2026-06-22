
module sudo_core::orders {
    use std::type_name::{ Self };
    use std::option::{Self, Option};

    use sui::balance::{Self, Balance};
    use sui::object::{Self, ID};

    use sudo_core::rate::Rate;
    use sudo_core::decimal::{Self, Decimal};
    use sudo_core::agg_price::{Self, AggPrice};
    use sudo_core::position::{Position, PositionConfig, PositionInstantExitFeeConfig};
    use sudo_core::model::{ReservingFeeModel, FundingFeeModel};
    use sudo_core::pool::{
        Self, Vault, Symbol, LossProtectionVault,
        OpenPositionResult, DecreasePositionResult,
        OpenPositionResultV1_2, DecreasePositionResultV1_2,
        OpenPositionResultV1_3, DecreasePositionResultV1_3,
        OpenPositionResultV2, DecreasePositionResultV2,
        OpenPositionFailedEvent, DecreasePositionFailedEvent,
    };
    use sudo_core::fee::{Self, FeeConfig};

    friend sudo_core::market;

    const ERR_ORDER_ALREADY_EXECUTED: u64 = 301;
    const ERR_INDEX_PRICE_NOT_TRIGGERED: u64 = 302;
    const ERR_INVALID_FEE_COIN: u64 = 303;
    const ERR_INDEX_PRICE_THRESHOLD_EXCEEDED: u64 = 304;

    struct OpenPositionOrder<phantom C, phantom F> has store {
        executed: bool,
        created_at: u64,
        open_amount: u64,
        reserve_amount: u64,
        limited_index_price: AggPrice,
        collateral_price_threshold: Decimal,
        position_config: PositionConfig,
        collateral: Balance<C>,
        fee: Balance<F>,
    }

    struct OpenPositionOrderV1_1<phantom C, phantom F> has store {
        executed: bool,
        created_at: u64,
        open_amount: u64,
        reserve_amount: u64,
        limited_index_price: Decimal,
        collateral_price_threshold: Decimal,
        position_config: PositionConfig,
        collateral: Balance<C>,
        fee: Balance<F>,
    }

    struct DecreasePositionOrder<phantom F> has store {
        executed: bool,
        created_at: u64,
        take_profit: bool,
        decrease_amount: u64,
        limited_index_price: AggPrice,
        collateral_price_threshold: Decimal,
        fee: Balance<F>,
    }

    struct DecreasePositionOrderV1_1<phantom F> has store {
        executed: bool,
        created_at: u64,
        take_profit: bool,
        decrease_amount: u64,
        limited_index_price: Decimal,
        collateral_price_threshold: Decimal,
        fee: Balance<F>,
    }

    struct OpenPositionOrderV2<phantom C, phantom F> has store {
        executed: bool,
        created_at: u64,
        open_amount: u64,
        reserve_amount: u64,
        limited_index_price: Decimal,
        collateral_price_threshold: Decimal,
        position_config: PositionConfig,
        collateral: Balance<C>,
        fee: Balance<F>,
        scard_id: Option<ID>,
        scard_rebate_rate: Option<Rate>,
        referrer: address,
    }

    struct DecreasePositionOrderV2<phantom F> has store {
        executed: bool,
        created_at: u64,
        take_profit: bool,
        decrease_amount: u64,
        limited_index_price: Decimal,
        collateral_price_threshold: Decimal,
        fee: Balance<F>,
        scard_id: Option<ID>,
        scard_rebate_rate: Option<Rate>,
        referrer: address,
    }

    struct OpenMarketOrder<phantom C, phantom F> has store {
        executed: bool,
        created_at: u64,
        open_amount: u64,
        reserve_amount: u64,
        index_price: Decimal,
        index_price_threshold: Decimal,
        collateral_price_threshold: Decimal,
        position_config: PositionConfig,
        collateral: Balance<C>,
        fee: Balance<F>,
        scard_id: Option<ID>,
        scard_rebate_rate: Option<Rate>,
        referrer: address,
    }

    struct DecreaseMarketOrder<phantom F> has store {
        executed: bool,
        created_at: u64,
        take_profit: bool,
        decrease_amount: u64,
        limited_index_price: Decimal,
        index_price_threshold: Decimal,
        collateral_price_threshold: Decimal,
        fee: Balance<F>,
        scard_id: Option<ID>,
        scard_rebate_rate: Option<Rate>,
        referrer: address,
    }

    // === Events ===
    struct CreateOpenPositionOrderEvent has copy, drop {
        open_amount: u64,
        reserve_amount: u64,
        limited_index_price: Decimal,
        collateral_price_threshold: Decimal,
        position_config: PositionConfig,
        collateral_amount: u64,
        fee_amount: u64,
    }

    struct CreateDecreasePositionOrderEvent has copy, drop {
        take_profit: bool,
        decrease_amount: u64,
        limited_index_price: Decimal,
        collateral_price_threshold: Decimal,
        fee_amount: u64,
    }

    struct CreateOpenPositionOrderV2Event has copy, drop {
        open_amount: u64,
        reserve_amount: u64,
        limited_index_price: Decimal,
        collateral_price_threshold: Decimal,
        position_config: PositionConfig,
        collateral_amount: u64,
        fee_amount: u64,
        scard_id: Option<ID>,
        scard_rebate_rate: Option<Rate>,
    }

    struct CreateDecreasePositionOrderV2Event has copy, drop {
        take_profit: bool,
        decrease_amount: u64,
        limited_index_price: Decimal,
        collateral_price_threshold: Decimal,
        fee_amount: u64,
        scard_id: Option<ID>,
        scard_rebate_rate: Option<Rate>,
    }

    struct CreateOpenMarketOrderEvent has copy, drop {
        open_amount: u64,
        reserve_amount: u64,
        index_price: Decimal,
        index_price_threshold: Decimal,
        collateral_price_threshold: Decimal,
        position_config: PositionConfig,
        collateral_amount: u64,
        fee_amount: u64,
        scard_id: Option<ID>,
        scard_rebate_rate: Option<Rate>,
    }

    struct CreateDecreaseMarketOrderEvent has copy, drop {
        take_profit: bool,
        decrease_amount: u64,
        limited_index_price: Decimal,
        index_price_threshold: Decimal,
        collateral_price_threshold: Decimal,
        fee_amount: u64,
        scard_id: Option<ID>,
        scard_rebate_rate: Option<Rate>,
    }

    /// package function to create open position order
    /// @param timestamp: u64, timestamp of create open position order
    /// @param open_amount: u64, amount of open position
    /// @param reserve_amount: u64, amount of reserve
    /// @param limited_index_price: Decimal, limited index price
    /// @param collateral_price_threshold: Decimal, collateral price threshold
    /// @param position_config: PositionConfig, position config
    /// @param collateral: Balance<C>, collateral balance
    /// @param fee: Balance<F>, fee balance, ReservingFeeModel
    /// @param scard_id: Option<ID>, optional SudoCard ID
    /// @param scard_rebate_rate: Option<Rate>, optional SudoCard rebate rate
    public(friend) fun new_open_position_order_v2<C, F>(
        timestamp: u64,
        open_amount: u64,
        reserve_amount: u64,
        limited_index_price: Decimal,
        collateral_price_threshold: Decimal,
        position_config: PositionConfig,
        collateral: Balance<C>,
        fee: Balance<F>,
        scard_id: Option<ID>,
        scard_rebate_rate: Option<Rate>,
        referrer: address,
    ): (
        OpenPositionOrderV2<C, F>,
        CreateOpenPositionOrderV2Event
    ) {
        // fee coin type has to be the same as collateral
        assert!(
            type_name::get<C>() == type_name::get<F>(),
            ERR_INVALID_FEE_COIN
        );

        let event = CreateOpenPositionOrderV2Event {
            open_amount,
            reserve_amount,
            limited_index_price,
            collateral_price_threshold,
            position_config,
            collateral_amount: balance::value(&collateral),
            fee_amount: balance::value(&fee),
            scard_id,
            scard_rebate_rate,
        };
        let order = OpenPositionOrderV2 {
            executed: false,
            created_at: timestamp,
            open_amount,
            reserve_amount,
            limited_index_price,
            collateral_price_threshold,
            position_config,
            collateral,
            fee,
            scard_id,
            scard_rebate_rate,
            referrer,
        };

        (order, event)
    }

    /// package function to create decrease position order
    /// @param timestamp: u64, timestamp of create decrease position order
    /// @param take_profit: bool, take profit
    /// @param decrease_amount: u64, amount of decrease position
    /// @param limited_index_price: Decimal, limited index price
    /// @param collateral_price_threshold: Decimal, collateral price threshold
    /// @param fee: Balance<F>, fee balance, ReservingFeeModel
    /// @param scard_id: Option<ID>, optional SudoCard ID
    /// @param scard_rebate_rate: Option<Rate>, optional SudoCard rebate rate
    public(friend) fun new_decrease_position_order_v2<F>(
        timestamp: u64,
        take_profit: bool,
        decrease_amount: u64,
        limited_index_price: Decimal,
        collateral_price_threshold: Decimal,
        fee: Balance<F>,
        scard_id: Option<ID>,
        scard_rebate_rate: Option<Rate>,
        referrer: address,
    ): (
        DecreasePositionOrderV2<F>,
        CreateDecreasePositionOrderV2Event
    ) {
        let event = CreateDecreasePositionOrderV2Event {
            take_profit,
            decrease_amount,
            limited_index_price,
            collateral_price_threshold,
            fee_amount: balance::value(&fee),
            scard_id,
            scard_rebate_rate,
        };
        let order = DecreasePositionOrderV2 {
            executed: false,
            created_at: timestamp,
            take_profit,
            decrease_amount,
            limited_index_price,
            collateral_price_threshold,
            fee,
            scard_id,
            scard_rebate_rate,
            referrer,
        };

        (order, event)
    }


    public(friend) fun new_open_market_order<C, F>(
        timestamp: u64,
        open_amount: u64,
        reserve_amount: u64,
        index_price: Decimal,
        index_price_threshold: Decimal,
        collateral_price_threshold: Decimal,
        position_config: PositionConfig,
        collateral: Balance<C>,
        fee: Balance<F>,
        scard_id: Option<ID>,
        scard_rebate_rate: Option<Rate>,
        referrer: address,
    ): (
        OpenMarketOrder<C, F>,
        CreateOpenMarketOrderEvent
    ) {
        assert!(
            type_name::get<C>() == type_name::get<F>(),
            ERR_INVALID_FEE_COIN
        );

        let event = CreateOpenMarketOrderEvent {
            open_amount,
            reserve_amount,
            index_price,
            index_price_threshold,
            collateral_price_threshold,
            position_config,
            collateral_amount: balance::value(&collateral),
            fee_amount: balance::value(&fee),
            scard_id,
            scard_rebate_rate,
        };
        let order = OpenMarketOrder {
            executed: false,
            created_at: timestamp,
            open_amount,
            reserve_amount,
            index_price,
            index_price_threshold,
            collateral_price_threshold,
            position_config,
            collateral,
            fee,
            scard_id,
            scard_rebate_rate,
            referrer,
        };

        (order, event)
    }

    /// friend function to create decrease market order
    /// @param timestamp: u64, timestamp of create decrease market order
    /// @param take_profit: bool, take profit
    /// @param decrease_amount: u64, amount of decrease market
    /// @param limited_index_price: Decimal, limited index price
    /// @param index_price_threshold: Decimal, index price threshold
    /// @param collateral_price_threshold: Decimal, collateral price threshold
    /// @param fee: Balance<F>, fee balance, ReservingFeeModel
    /// @param scard_id: Option<ID>, optional SudoCard ID
    /// @param scard_rebate_rate: Option<Rate>, optional SudoCard rebate rate
    /// @param referrer: address, referrer address
    public(friend) fun new_decrease_market_order<F>(
        timestamp: u64,
        take_profit: bool,
        decrease_amount: u64,
        limited_index_price: Decimal,
        index_price_threshold: Decimal,
        collateral_price_threshold: Decimal,
        fee: Balance<F>,
        scard_id: Option<ID>,
        scard_rebate_rate: Option<Rate>,
        referrer: address,
    ): (
        DecreaseMarketOrder<F>,
        CreateDecreaseMarketOrderEvent
    ) {
        let event = CreateDecreaseMarketOrderEvent {
            take_profit,
            decrease_amount,
            limited_index_price,
            index_price_threshold,
            collateral_price_threshold,
            fee_amount: balance::value(&fee),
            scard_id,
            scard_rebate_rate,
        };
        let order = DecreaseMarketOrder {
            executed: false,
            created_at: timestamp,
            take_profit,
            decrease_amount,
            limited_index_price,
            index_price_threshold,
            collateral_price_threshold,
            fee,
            scard_id,
            scard_rebate_rate,
            referrer,
        };

        (order, event)
    }

    /// friend function to execute open market order
    /// @param order: &mut OpenMarketOrder<C, F>, open market order
    /// @param vault: &mut Vault<C>, vault
    /// @param symbol: &mut Symbol, symbol
    /// @param fee_config: &FeeConfig, fee config
    /// @param reserving_fee_model: &ReservingFeeModel, reserving fee model
    /// @param funding_fee_model: &FundingFeeModel, funding fee model
    public(friend) fun execute_open_market_order<C, F>(
        order: &mut OpenMarketOrder<C, F>,
        vault: &mut Vault<C>,
        symbol: &mut Symbol,
        fee_config: &FeeConfig,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_price: &AggPrice,
        index_price: &AggPrice,
        referral_rate: Rate,
        long: bool,
        lp_supply_amount: Decimal,
        timestamp: u64,
        oi_funding_enabled: bool,
    ): (OpenPositionResultV2<C>, Balance<F>) {
        assert!(
            !order.executed,
            ERR_ORDER_ALREADY_EXECUTED
        );

        let current_price = agg_price::price_of(index_price);
        let price_diff = decimal::diff(current_price, order.index_price);
        assert!(
            decimal::le(&price_diff, &order.index_price_threshold),
            ERR_INDEX_PRICE_THRESHOLD_EXCEEDED,
        );

        order.executed = true;
        let fee = balance::withdraw_all(&mut order.fee);

        let result = pool::open_position_v2_1(
            vault,
            symbol,
            fee_config,
            reserving_fee_model,
            funding_fee_model,
            &order.position_config,
            collateral_price,
            index_price,
            &mut order.collateral,
            order.collateral_price_threshold,
            referral_rate,
            order.scard_rebate_rate,
            long,
            order.open_amount,
            order.reserve_amount,
            lp_supply_amount,
            timestamp,
            order.referrer,
            oi_funding_enabled,
        );

        (result, fee)
    }

    /// package function to destroy open position order
    /// @param order: OpenPositionOrder<C, F>, open position order
    public(friend) fun destroy_open_position_order_v2<C, F>(order: OpenPositionOrderV2<C, F>,)
        : (
        Balance<C>, Balance<F>
    ) {
        let OpenPositionOrderV2 {
            executed: _,
            created_at: _,
            open_amount: _,
            reserve_amount: _,
            limited_index_price: _,
            collateral_price_threshold: _,
            position_config: _,
            collateral,
            fee,
            scard_id: _,
            scard_rebate_rate: _,
            referrer: _,
        } = order;

        (collateral, fee)
    }

    public(friend) fun destroy_open_market_order<C, F>(order: OpenMarketOrder<C, F>,)
        : (
        Balance<C>, Balance<F>
    ) {
        let OpenMarketOrder {
            executed: _,
            created_at: _,
            open_amount: _,
            reserve_amount: _,
            index_price: _,
            index_price_threshold: _,
            collateral_price_threshold: _,
            position_config: _,
            collateral,
            fee,
            scard_id: _,
            scard_rebate_rate: _,
            referrer: _,
        } = order;

        (collateral, fee)
    }

    public(friend) fun execute_decrease_market_order<C, F>(
        order: &mut DecreaseMarketOrder<F>,
        vault: &mut Vault<C>,
        symbol: &mut Symbol,
        fee_config: &FeeConfig,
        position: &mut Position<C>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_price: &AggPrice,
        index_price: &AggPrice,
        referral_rate: Rate,
        long: bool,
        lp_supply_amount: Decimal,
        instant_exit_fee_config: &PositionInstantExitFeeConfig,
        timestamp: u64,
        oi_funding_enabled: bool,
    ): (
        DecreasePositionResultV2<C>,
        Balance<F>
    ) {
        assert!(
            !order.executed,
            ERR_ORDER_ALREADY_EXECUTED
        );

        let current_price = agg_price::price_of(index_price);
        let price_diff = decimal::diff(current_price, order.limited_index_price);
        assert!(
            decimal::le(&price_diff, &order.index_price_threshold),
            ERR_INDEX_PRICE_THRESHOLD_EXCEEDED,
        );

        // update order status
        order.executed = true;
        // withdraw fee
        let fee = balance::withdraw_all(&mut order.fee);
        // decrease position in pool with instant exit fee support
        let limited_index_price = agg_price::from_price(
            pool::symbol_price_config(symbol),
            order.limited_index_price,
        );
        let result = pool::decrease_position_v2_1(
            vault,
            symbol,
            fee_config,
            position,
            reserving_fee_model,
            funding_fee_model,
            collateral_price,
            &limited_index_price,
            order.collateral_price_threshold,
            referral_rate,
            order.scard_rebate_rate,
            long,
            order.decrease_amount,
            lp_supply_amount,
            instant_exit_fee_config,
            timestamp,
            order.referrer,
            oi_funding_enabled,
        );

        (result, fee)
    }

    // New function with loss protection vault support for market orders
    public(friend) fun execute_decrease_market_order_with_loss_protection<C, F>(
        order: &mut DecreaseMarketOrder<F>,
        vault: &mut Vault<C>,
        symbol: &mut Symbol,
        fee_rate: Rate,
        position: &mut Position<C>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_price: &AggPrice,
        index_price: &AggPrice,
        referral_rate: Rate,
        long: bool,
        lp_supply_amount: Decimal,
        instant_exit_fee_config: &PositionInstantExitFeeConfig,
        timestamp: u64,
        oi_funding_enabled: bool,
        loss_protection_vault: &mut LossProtectionVault<C>,
        loss_percentage: Rate,
    ): (
        DecreasePositionResultV2<C>,
        Balance<F>
    ) {
        assert!(
            !order.executed,
            ERR_ORDER_ALREADY_EXECUTED
        );

        let current_price = agg_price::price_of(index_price);
        let price_diff = decimal::diff(current_price, order.limited_index_price);
        assert!(
            decimal::le(&price_diff, &order.index_price_threshold),
            ERR_INDEX_PRICE_THRESHOLD_EXCEEDED,
        );

        // update order status
        order.executed = true;
        // withdraw fee
        let fee = balance::withdraw_all(&mut order.fee);
        // decrease position in pool with instant exit fee support and loss protection
        let limited_index_price = agg_price::from_price(
            pool::symbol_price_config(symbol),
            order.limited_index_price,
        );

        let result = pool::decrease_position_v2_1_with_loss_protection(
            vault,
            symbol,
            fee_rate,
            position,
            reserving_fee_model,
            funding_fee_model,
            collateral_price,
            &limited_index_price,
            order.collateral_price_threshold,
            referral_rate,
            order.scard_rebate_rate,
            long,
            order.decrease_amount,
            lp_supply_amount,
            instant_exit_fee_config,
            timestamp,
            order.referrer,
            oi_funding_enabled,
            loss_protection_vault,
            loss_percentage,
        );

        (result, fee)
    }

    public(friend) fun destroy_decrease_position_order_v2<F>(
        order: DecreasePositionOrderV2<F>,
    ): Balance<F> {
        let DecreasePositionOrderV2 {
            executed: _,
            created_at: _,
            take_profit: _,
            decrease_amount: _,
            limited_index_price: _,
            collateral_price_threshold: _,
            scard_id: _,
            scard_rebate_rate: _,
            referrer: _,
            fee,
        } = order;

        fee
    }

    public(friend) fun destroy_decrease_market_order<F>(order: DecreaseMarketOrder<F>,)
        : Balance<F> {
        let DecreaseMarketOrder {
            executed: _,
            created_at: _,
            take_profit: _,
            decrease_amount: _,
            limited_index_price: _,
            index_price_threshold: _,
            collateral_price_threshold: _,
            fee,
            scard_id: _,
            scard_rebate_rate: _,
            referrer: _,
        } = order;

        fee
    }

    // Getter for scard_id in OpenPositionOrder
    public(friend) fun get_scard_id_from_open_order_v2<C, F>(order: &OpenPositionOrderV2<C, F>)
        : &Option<ID> {
        &order.scard_id
    }

    public(friend) fun get_scard_id_from_open_market_order<C, F>(order: &OpenMarketOrder<C, F>)
        : &Option<ID> {
        &order.scard_id
    }

    // Getter for scard_id in DecreasePositionOrder
    public(friend) fun get_scard_id_from_decrease_order_v2<F>(order: &DecreasePositionOrderV2<F>)
        : &Option<ID> {
        &order.scard_id
    }

    public(friend) fun get_scard_id_from_decrease_market_order<F>(order: &DecreaseMarketOrder<F>)
        : &Option<ID> {
        &order.scard_id
    }

    // Getter for open_amount in OpenPositionOrderV2
    public(friend) fun get_open_amount<C, F>(order: &OpenPositionOrderV2<C, F>): u64 {
        order.open_amount
    }

    // Getter for open_amount in OpenMarketOrder
    public(friend) fun get_open_amount_market_order<C, F>(order: &OpenMarketOrder<C, F>): u64 {
        order.open_amount
    }

    // Getter for decrease_amount in DecreasePositionOrderV2
    public(friend) fun get_decrease_amount<F>(order: &DecreasePositionOrderV2<F>): u64 {
        order.decrease_amount
    }

    // Getter for decrease_amount in DecreaseMarketOrder
    public(friend) fun get_decrease_amount_market_order<F>(order: &DecreaseMarketOrder<F>): u64 {
        order.decrease_amount
    }

    /// Execute open position order with separate trigger and execution prices.
    /// index_price: Raw market price for trigger check
    /// execution_price: Price with price impact applied for execution
    public(friend) fun execute_open_position_order_v2_2<C, F>(
        order: &mut OpenPositionOrderV2<C, F>,
        vault: &mut Vault<C>,
        symbol: &mut Symbol,
        fee_config: &FeeConfig,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_price: &AggPrice,
        index_price: &AggPrice,
        execution_price: &AggPrice,
        referral_rate: Rate,
        long: bool,
        lp_supply_amount: Decimal,
        timestamp: u64,
        oi_funding_enabled: bool,
    ): (OpenPositionResultV2<C>, Balance<F>) {
        assert!(
            !order.executed,
            ERR_ORDER_ALREADY_EXECUTED
        );
        // Trigger check uses raw index_price
        if (long) {
            assert!(
                decimal::le(
                    &agg_price::price_of(index_price),
                    &order.limited_index_price
                ),
                ERR_INDEX_PRICE_NOT_TRIGGERED,
            );
        } else {
            assert!(
                decimal::ge(
                    &agg_price::price_of(index_price),
                    &order.limited_index_price
                ),
                ERR_INDEX_PRICE_NOT_TRIGGERED,
            );
        };

        // update order status
        order.executed = true;
        // withdraw fee
        let fee = balance::withdraw_all(&mut order.fee);

        // open position in pool using execution_price (which has price impact applied)
        let result = pool::open_position_v2_1(
            vault,
            symbol,
            fee_config,
            reserving_fee_model,
            funding_fee_model,
            &order.position_config,
            collateral_price,
            execution_price,
            &mut order.collateral,
            order.collateral_price_threshold,
            referral_rate,
            order.scard_rebate_rate,
            long,
            order.open_amount,
            order.reserve_amount,
            lp_supply_amount,
            timestamp,
            order.referrer,
            oi_funding_enabled,
        );

        (result, fee)
    }

    /// Execute decrease position order with separate trigger and execution prices.
    /// index_price: Raw market price for trigger check
    /// execution_price: Price with price impact applied for execution
    public(friend) fun execute_decrease_position_order_v2_2<C, F>(
        order: &mut DecreasePositionOrderV2<F>,
        vault: &mut Vault<C>,
        symbol: &mut Symbol,
        fee_config: &FeeConfig,
        position: &mut Position<C>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_price: &AggPrice,
        index_price: &AggPrice,
        execution_price: &AggPrice,
        referral_rate: Rate,
        long: bool,
        lp_supply_amount: Decimal,
        instant_exit_fee_config: &PositionInstantExitFeeConfig,
        timestamp: u64,
        oi_funding_enabled: bool,
    ): (
        DecreasePositionResultV2<C>,
        Balance<F>
    ) {
        assert!(
            !order.executed,
            ERR_ORDER_ALREADY_EXECUTED
        );
        // Trigger check uses raw index_price
        if ((long && order.take_profit) || (!long && !order.take_profit)) {
            // Take Profit Logic (Limit Order)
            assert!(
                decimal::ge(
                    &agg_price::price_of(index_price),
                    &order.limited_index_price
                ),
                ERR_INDEX_PRICE_NOT_TRIGGERED,
            );
        } else {
            // This is a Stop Loss Limit Order
            assert!(
                decimal::le(
                    &agg_price::price_of(index_price),
                    &order.limited_index_price
                ),
                ERR_INDEX_PRICE_NOT_TRIGGERED,
            );
        };

        // update order status
        order.executed = true;
        // withdraw fee
        let fee = balance::withdraw_all(&mut order.fee);
        // decrease position in pool using execution_price (which has price impact applied)
        let result = pool::decrease_position_v2_1(
            vault,
            symbol,
            fee_config,
            position,
            reserving_fee_model,
            funding_fee_model,
            collateral_price,
            execution_price,
            order.collateral_price_threshold,
            referral_rate,
            order.scard_rebate_rate,
            long,
            order.decrease_amount,
            lp_supply_amount,
            instant_exit_fee_config,
            timestamp,
            order.referrer,
            oi_funding_enabled,
        );

        (result, fee)
    }

    // v2 with loss protection - uses execution_price for price impact
    public(friend) fun execute_decrease_position_order_v2_2_with_loss_protection<C, F>(
        order: &mut DecreasePositionOrderV2<F>,
        vault: &mut Vault<C>,
        symbol: &mut Symbol,
        fee_rate: Rate,
        position: &mut Position<C>,
        reserving_fee_model: &ReservingFeeModel,
        funding_fee_model: &FundingFeeModel,
        collateral_price: &AggPrice,
        index_price: &AggPrice,
        execution_price: &AggPrice,
        referral_rate: Rate,
        long: bool,
        lp_supply_amount: Decimal,
        instant_exit_fee_config: &PositionInstantExitFeeConfig,
        timestamp: u64,
        oi_funding_enabled: bool,
        loss_protection_vault: &mut LossProtectionVault<C>,
        loss_percentage: Rate,
    ): (
        DecreasePositionResultV2<C>,
        Balance<F>
    ) {
        assert!(
            !order.executed,
            ERR_ORDER_ALREADY_EXECUTED
        );
        // Trigger check uses raw index_price
        if ((long && order.take_profit) || (!long && !order.take_profit)) {
            // Take Profit Logic (Limit Order)
            assert!(
                decimal::ge(
                    &agg_price::price_of(index_price),
                    &order.limited_index_price
                ),
                ERR_INDEX_PRICE_NOT_TRIGGERED,
            );
        } else {
            // This is a Stop Loss Limit Order
            assert!(
                decimal::le(
                    &agg_price::price_of(index_price),
                    &order.limited_index_price
                ),
                ERR_INDEX_PRICE_NOT_TRIGGERED,
            );
        };

        // update order status
        order.executed = true;
        // withdraw fee
        let fee = balance::withdraw_all(&mut order.fee);
        // decrease position in pool with loss protection using execution_price (which has price impact applied)
        let result = pool::decrease_position_v2_1_with_loss_protection(
            vault,
            symbol,
            fee_rate,
            position,
            reserving_fee_model,
            funding_fee_model,
            collateral_price,
            execution_price,
            order.collateral_price_threshold,
            referral_rate,
            order.scard_rebate_rate,
            long,
            order.decrease_amount,
            lp_supply_amount,
            instant_exit_fee_config,
            timestamp,
            order.referrer,
            oi_funding_enabled,
            loss_protection_vault,
            loss_percentage,
        );

        (result, fee)
    }
}