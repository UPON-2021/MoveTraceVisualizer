module sudo_core::admin {
    use sui::transfer;
    use sui::object::{Self, UID};
    use sui::tx_context::{Self, TxContext};

    friend sudo_core::slp;

    struct AdminCap has key {
        id: UID,
    }

    #[lint_allow(self_transfer)]
    public(friend) fun create_admin_cap(ctx: &mut TxContext) {
        let admin_cap = AdminCap { id: object::new(ctx) };
        transfer::transfer(admin_cap, tx_context::sender(ctx));
    }

    /// Transfers the AdminCap to a new owner
    public entry fun transfer_admin_cap(admin_cap: AdminCap, new_owner: address) {
        transfer::transfer(admin_cap, new_owner);
    }
}