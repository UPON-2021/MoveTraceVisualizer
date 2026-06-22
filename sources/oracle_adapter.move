module sudo_core::oracle_adapter {
    use sui::clock::Clock;

    use pyth_v1::price_info::PriceInfoObject as PythFeeder;
    use pyth_lazer::update_v2::Update as UpdateV2;
    use stork::state::StorkState;

    use zo_oracle::core::{Self, OracleRegistry, NormalizedPrice};
    use zo_oracle::oracle as zo_oracle_adapter;

    /// Emitted when slippage validation is performed between two price sources.
    struct SlippageValidated has copy, drop {
        price_a: u128,
        price_b: u128,
        deviation_scaled: u128,
        threshold: u128,
    }

    // deprecated: use get_validated_pyth_pro_price_v2
    #[allow(unused_type_parameter)]
    public fun get_validated_price<I>(
        _registry: &OracleRegistry,
        _pyth_feeder: &PythFeeder,
        _stork_state: &StorkState,
        _clock: &Clock,
        _max_staleness_seconds: u64,
    ): NormalizedPrice {
        abort(0)
    }

    // deprecated
    #[allow(unused_type_parameter)]
    public fun get_pyth_pro_price_v2<I>(
        _registry: &OracleRegistry,
        _update: &UpdateV2,
        _clock: &Clock,
        _max_staleness_ms: u64,
    ): NormalizedPrice {
        abort(0)
    }

    public fun get_validated_pyth_pro_price_v2<I>(
        registry: &OracleRegistry,
        update: &UpdateV2,
        stork_state: &StorkState,
        clock: &Clock,
        max_staleness_ms: u64,
    ): NormalizedPrice {
        zo_oracle_adapter::get_validated_pyth_pro_price_v2<I>(
            registry,
            update,
            stork_state,
            clock,
            max_staleness_ms,
        )
    }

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
}
