
module sudo_core::slp {
    use std::option;

    use sui::transfer;
    use sui::coin;
    use sui::url;
    use sui::tx_context::TxContext;

    use sudo_core::rate;
    use sudo_core::market::create_market;
    use sudo_core::admin::create_admin_cap;

    struct SLP has drop {}

    fun init(witness: SLP, ctx: &mut TxContext) {
        create_admin_cap(ctx);

        let (treasury, metadata) = coin::create_currency(
            witness,
            6,
            b"SLP",
            b"Sudo LP Token",
            b"LP Token for Sudo Market",
            option::some(url::new_unsafe_from_bytes(
                b"https://arweave.net/_SEJoeyOw0uVJbu-kcJZ1BFP1E5j4OWOdQnv4s51rU0"
            )),
            ctx,
        );
        transfer::public_freeze_object(metadata);

        create_market(
            coin::treasury_into_supply(treasury),
            rate::from_percent(5),
            ctx,
        );
    }
}
