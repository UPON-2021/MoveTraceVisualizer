module sudo_nft::card {

    use std::string::{Self};

    use sui::event;
    use sui::coin::{Self, Coin};
    use sui::display::{Self};
    use sui::kiosk::{Self, Kiosk, KioskOwnerCap};
    use sui::object::{Self, ID, UID};
    use sui::package::{Self};
    use sui::sui::{SUI};
    use sui::table::{Self, Table};
    use sui::transfer::{Self, Receiving};
    use sui::transfer_policy::{Self, TransferPolicy};
    use sui::tx_context::{Self, TxContext};

    struct CARD has drop {}

    struct AdminCap has key, store {
        id: UID,
    }

    struct SudoCard has key, store {
        id: UID,
        number: u16,
        tier: u8,
        level: u16,
        points: u64,
    }

    struct CardRegistry has key {
        id: UID,
        cards: Table<ID, u16>,
    }

    struct CardTracker has key {
        id: UID,
        tier: u8,
        current_count: u16,
        max_count: u16,
    }

    struct Points has key, store {
        id: UID,
        amount: u64,
    }

    struct MintSettings has key {
        id: UID,
        public_mint_price: u64,
        mint_ticket_mint_price: u64,
    }

    struct MintTicket has key, store {
        id: UID,
        tier: u8,
        initial_points: u64,
        // MintTicket must be used before this epoch.
        expiration_epoch: u64,
    }

    // === Hot Potato ===

    struct DestroyPointsCap {
        points_id: ID,
    }

    // === Events ===

    struct Minted has copy, drop {
        id: ID,
        tier: u8,
        minter: address,
    }

    struct PointsCreated has copy, drop {
        id: ID,
        beneficiary: address,
        amount: u64,
    }

    struct PointsRedeemed has copy, drop {
        card: ID,
        amount: u64,
    }

    struct PointsDestroyed has copy, drop {
        id: ID,
        amount: u64,
    }

    struct LevelUp has copy, drop {
        card: ID,
        old_level: u16,
        new_level: u16,
    }

    // === Constants ===

    const DEFAULT_PUBLIC_MINT_PRICE: u64 = 30_000_000_000;
    const DEFAULT_MINT_TICKET_MINT_PRICE: u64 = 20_000_000_000;
    const BLACK_CARD_TIER: u8 = 0;
    const TIER0_CARD_MAX_COUNT: u16 = 136;
    const EMERALD_CARD_TIER: u8 = 1;
    const TIER1_CARD_MAX_COUNT: u16 = 600;
    const SILVER_CARD_TIER: u8 = 2;
    const TIER2_CARD_MAX_COUNT: u16 = 1486;
    const MAX_CARD_COUNT: u16 = 2222;
    const MINT_TICKET_EXPIRATION_EPOCHS: u64 = 30;
    const BASE_POINTS: u64 = 1000;
    const GROWTH_FACTOR: u64 = 2000;
    const CAP_LEVEL: u16 = 25;

    // === Errors ===

    const EInvalidPaymentAmount: u64 = 1;
    const ENotEnoughPointsForRedemption: u64 = 2;
    const ENotEnoughPointsForLevelUp: u64 = 3;
    const EPointsIdMismatch: u64 = 4;
    const EMaxCardCountAlreadyReached: u64 = 5;
    const ECardTrackerAndMintTicketTierNotMatch: u64 = 6;
    const ECardTrackerMaxAlreadyReached: u64 = 7;
    const EInvalidTier: u64 = 8;
    const EMintTicketHasExpired: u64 = 9;
    const ECardTrackerAndMintTierNotMatch: u64 = 10;
    const EMaxLevelReached: u64 = 11;

    fun init(
        otw: CARD,
        ctx: &mut TxContext,
    ) {
        let publisher = package::claim(otw, ctx);

        let admin_cap = AdminCap {
            id: object::new(ctx),
        };

        let settings = MintSettings {
            id: object::new(ctx),
            public_mint_price: DEFAULT_PUBLIC_MINT_PRICE,
            mint_ticket_mint_price: DEFAULT_MINT_TICKET_MINT_PRICE,
        };

        // Create 3 card trackers, one for each tier.
        let i = (0 as u8);
        while (i < 3) {
            let count: u16 = max_count_for_tier(i);
            let tracker = CardTracker {
                id: object::new(ctx),
                tier: i,
                current_count: 0,
                max_count: count,
            };
            transfer::share_object(tracker);
            i = i + 1;
        };

        let registry = CardRegistry {
            id: object::new(ctx),
            cards: table::new(ctx),
        };
        transfer::share_object(registry);

        let card_display = display::new<SudoCard>(&publisher, ctx);
        display::add(&mut card_display, string::utf8(b"name"), string::utf8(b"Sudo Membership Card #{number}"));
        display::add(&mut card_display, string::utf8(b"description"), string::utf8(b"A membership card for the Sudo platform."));
        display::add(&mut card_display, string::utf8(b"link"), string::utf8(b"https://www.sudo.finance/"));
        display::add(&mut card_display, string::utf8(b"project_url"), string::utf8(b"https://scard.sudo.finance/"));
        display::add(&mut card_display, string::utf8(b"creator"), string::utf8(b"Sudo Finance x Studio Mirai"));
        display::add(&mut card_display, string::utf8(b"number"), string::utf8(b"{number}"));
        display::add(&mut card_display, string::utf8(b"tier"), string::utf8(b"{tier}"));
        display::add(&mut card_display, string::utf8(b"points"), string::utf8(b"{points}"));
        display::add(&mut card_display, string::utf8(b"level"), string::utf8(b"{level}"));
        display::add(&mut card_display, string::utf8(b"image_url"), string::utf8(b"https://img.sudo.finance/{id}.webp"));
        display::update_version(&mut card_display);

        let mint_ticket_display = display::new<MintTicket>(&publisher, ctx);
        display::add(&mut mint_ticket_display, string::utf8(b"name"), string::utf8(b"S Card Mint Ticket"));
        display::add(&mut mint_ticket_display, string::utf8(b"description"), string::utf8(b"A mint ticket for the Sudo membership card"));
        display::add(&mut mint_ticket_display, string::utf8(b"link"), string::utf8(b"https://www.sudo.finance/"));
        display::add(&mut mint_ticket_display, string::utf8(b"project_url"), string::utf8(b"https://scard.sudo.finance/"));
        display::add(&mut mint_ticket_display, string::utf8(b"creator"), string::utf8(b"Sudo Finance x Studio Mirai"));
        display::add(&mut mint_ticket_display, string::utf8(b"tier"), string::utf8(b"{tier}"));
        display::add(&mut mint_ticket_display, string::utf8(b"initial_points"), string::utf8(b"{initial_points}"));
        display::add(&mut mint_ticket_display, string::utf8(b"image_url"), string::utf8(b"https://s3.ap-northeast-1.amazonaws.com/img.sudo.finance/1.png"));
        display::update_version(&mut mint_ticket_display);

        let (policy, policy_cap) = transfer_policy::new<SudoCard>(&publisher, ctx);
        transfer::public_share_object(policy);
        transfer::public_transfer(policy_cap, tx_context::sender(ctx));
        
        transfer::public_transfer(admin_cap, tx_context::sender(ctx));
        transfer::public_transfer(publisher, tx_context::sender(ctx));
        transfer::public_transfer(card_display, tx_context::sender(ctx));
        transfer::public_transfer(mint_ticket_display, tx_context::sender(ctx));

        transfer::share_object(settings);
    }

    /// Create a Points object, which can be then be transferred freely to
    /// an address or object.
    public fun admin_create_points(
        _: &AdminCap,
        amount: u64,
        beneficiary: address,
        ctx: &mut TxContext,
    ) {
        let points = Points {
            id: object::new(ctx),
            amount: amount,
        };

        event::emit(PointsCreated { id: object::id(&points), beneficiary: beneficiary, amount: amount });

        transfer::transfer(points, beneficiary);
    }

    /// Update the mint settings.
    public fun admin_update_mint_settings(
        _: &AdminCap,
        public_mint_price: u64,
        mint_ticket_mint_price: u64,
        settings: &mut MintSettings,
    ) {
        settings.public_mint_price = public_mint_price;
        settings.mint_ticket_mint_price = mint_ticket_mint_price;
    }

    public fun admin_update_card_tracker_max_count(
        _: &AdminCap,
        tracker: &mut CardTracker,
        new_max_count: u16,
    ) {
        tracker.max_count = new_max_count;
    }

    /// Issue a mint ticket to an address.
    public fun admin_issue_mint_ticket(
        _: &AdminCap,
        tier: u8,
        beneficiary: address,
        initial_points: u64,
        ctx: &mut TxContext,
    ) {
        assert!(tier >= BLACK_CARD_TIER && tier <= SILVER_CARD_TIER, EInvalidTier);

        let ticket = MintTicket {
            id: object::new(ctx),
            tier: tier,
            initial_points: initial_points,
            // TODO: is this 30 days?
            expiration_epoch: tx_context::epoch(ctx) + MINT_TICKET_EXPIRATION_EPOCHS,
        };

        transfer::transfer(ticket, beneficiary);
    }

    public fun admin_mint(
        _: &AdminCap,
        tier: u8,
        initial_points: u64,
        payment: Coin<SUI>,
        kiosk: &mut Kiosk,
        kiosk_owner_cap: &KioskOwnerCap,
        policy: &TransferPolicy<SudoCard>,
        tracker: &mut CardTracker,
        registry: &mut CardRegistry,
        ctx: &mut TxContext,
    ) {
        // Assert that max card count (2222) has not been reached.
        assert!((table::length(&registry.cards) as u16) < MAX_CARD_COUNT, EMaxCardCountAlreadyReached);
        // Assert given card tracker tier matches the requested tier.
        assert!(tracker.tier == tier, ECardTrackerAndMintTierNotMatch);
        // Assert max card count for the requested tier has not been reached.
        assert!(tracker.current_count < tracker.max_count, ECardTrackerMaxAlreadyReached);

        mint(payment, initial_points, tier, kiosk, kiosk_owner_cap, policy, tracker, registry, ctx);
    }

    public fun public_mint_silver_card(
        payment: Coin<SUI>,
        kiosk: &mut Kiosk,
        kiosk_owner_cap: &KioskOwnerCap,
        policy: &TransferPolicy<SudoCard>,
        tracker: &mut CardTracker,
        registry: &mut CardRegistry,
        settings: &MintSettings,
        ctx: &mut TxContext,
    ) {
        // Assert payment amount is correct.
        assert!(coin::value(&payment) == settings.public_mint_price, EInvalidPaymentAmount);
        // Assert that max card count (2222) has not been reached.
        assert!((table::length(&registry.cards) as u16) < MAX_CARD_COUNT, EMaxCardCountAlreadyReached);
        // Assert given card tracker tier matches the silver tier.
        assert!(tracker.tier == SILVER_CARD_TIER, ECardTrackerAndMintTierNotMatch);
        // Assert max card count for the silver tier has not been reached.
        assert!(tracker.current_count < tracker.max_count, ECardTrackerMaxAlreadyReached);

        mint(payment, 0, SILVER_CARD_TIER, kiosk, kiosk_owner_cap, policy, tracker, registry, ctx);
    }

    /// Mint a Card and lock it into the provided Kiosk.
    public fun mint_with_mint_ticket(
        ticket: MintTicket,
        payment: Coin<SUI>,
        kiosk: &mut Kiosk,
        kiosk_owner_cap: &KioskOwnerCap,
        policy: &TransferPolicy<SudoCard>,
        tracker: &mut CardTracker,
        registry: &mut CardRegistry,
        settings: &MintSettings,
        ctx: &mut TxContext,
    ) {
        let MintTicket { id, tier, initial_points, expiration_epoch } = ticket;

        // Assert mint ticket has not expired.
        assert!(tx_context::epoch(ctx) < expiration_epoch, EMintTicketHasExpired);
        // Assert payment amount is correct.
        assert!(coin::value(&payment) == settings.mint_ticket_mint_price, EInvalidPaymentAmount);
        // Assert that max card count (2222) has not been reached.
        assert!((table::length(&registry.cards) as u16) <= MAX_CARD_COUNT, EMaxCardCountAlreadyReached);
        // Assert given card tracker tier matches the mint ticket tier.
        assert!(tracker.tier == tier, ECardTrackerAndMintTicketTierNotMatch);
        // Assert max card count for the requested tier has not been reached.
        assert!(tracker.current_count < tracker.max_count, ECardTrackerMaxAlreadyReached);

        mint(payment, initial_points, tier, kiosk, kiosk_owner_cap, policy, tracker, registry, ctx);

        // Burn mint ticket
        object::delete(id);
    }

    /// Receive a Points object.
    public fun receive_points(
        card: &mut SudoCard,
        points_to_receive: Receiving<Points>,
    ): Points {
        transfer::receive(&mut card.id, points_to_receive)
    }

    /// Consume a Points object, and add the corresponding number of points to a Card.
    public fun add_points(
        card: &mut SudoCard,
        points: Points,
    ) {
        card.points = card.points + points.amount;
        internal_destroy_points(points);
    }

    /// Redeem points from the card.
    /// 
    /// This function substracts the requested number of points from the card,
    /// and returns a new Points object plus a hot potato DestroyPointsCap.
    /// In order for a PTB to succeed, the DestroyPointsCap must be passed
    /// to destroy_redeemed_points() to destroy the redeemed points.
    public fun redeem_points(
        card: &mut SudoCard,
        amount: u64,
        ctx: &mut TxContext,
    ) {
        // Assert the card has enough points for the redemption.
        assert!(card.points >= amount, ENotEnoughPointsForRedemption);

        // Substract requested amount from card.
        card.points = card.points - amount;

        // Create and return new Points object.
        let points = Points {
            id: object::new(ctx),
            amount: amount,
        };

        let destroy_points_cap = DestroyPointsCap {
            points_id: object::id(&points)
        };

        event::emit(PointsRedeemed { card: object::id(card), amount: amount });

        destroy_redeemed_points(points, destroy_points_cap);
    }

    public fun level_up(
        card: &mut SudoCard,
        ctx: &mut TxContext,
    ) {
        let level_up_points: u64 = points_needed_for_level_up(card);

        // Assert the card has enough points for the redemption.
        assert!(card.points >= level_up_points, ENotEnoughPointsForLevelUp);
        assert!(card.level == CAP_LEVEL, EMaxLevelReached);

        redeem_points(card, level_up_points, ctx);

        let old_level = card.level;

        let new_level = old_level + 1;

        card.level = new_level;

        event::emit(LevelUp { card: object::id(card), old_level: old_level, new_level: new_level });
    }

    // === public read-only functions ===
    public fun get_tier(card: &SudoCard): u8 {
        card.tier
    }

    public fun get_level(card: &SudoCard): u16 {
        card.level
    }

    // === Internal functions ===
    fun mint(
        payment: Coin<SUI>,
        initial_points: u64,
        tier: u8,
        kiosk: &mut Kiosk,
        kiosk_owner_cap: &KioskOwnerCap,
        policy: &TransferPolicy<SudoCard>,
        tracker: &mut CardTracker,
        registry: &mut CardRegistry,
        ctx: &mut TxContext,
    ) {
        // Update CardTracker for the given tier
        tracker.current_count = tracker.current_count + 1;

        let card = SudoCard {
            id: object::new(ctx),
            number: tracker.current_count,
            tier: tier,
            points: initial_points,
            level: 0,
        };

        // Register the card in the registry.
        table::add(&mut registry.cards, object::id(&card), tracker.current_count);

        transfer::public_transfer(payment, @sudo_vault);

        let minter = tx_context::sender(ctx);

        event::emit(Minted { id: object::id(&card), tier: tier, minter: minter});

        kiosk::lock(kiosk, kiosk_owner_cap, policy, card);
    }

    fun destroy_redeemed_points(
        points: Points,
        cap: DestroyPointsCap,
    ) {
        assert!(cap.points_id == object::id(&points), EPointsIdMismatch);

        event::emit(PointsDestroyed { id: object::id(&points), amount: points.amount });

        internal_destroy_points(points);

        // TODO: Do we need to destory this object as well?
        let DestroyPointsCap { points_id: _ } = cap;
    }

    fun internal_destroy_points(
        points: Points,
    ) {
        let Points { id, amount: _ } = points;
        object::delete(id);
    }

    fun points_needed_for_level_up(
        card: & SudoCard,
    ): u64 {
        let level = card.level;

        let level_u64: u64 = (level as u64); // Convert level to u64

        let points_needed = BASE_POINTS + GROWTH_FACTOR * level_u64 * level_u64;

        (points_needed)
    }

    fun max_count_for_tier(
        tier: u8,
    ): u16 {
        if (tier == BLACK_CARD_TIER) {
            TIER0_CARD_MAX_COUNT
        } else if (tier == EMERALD_CARD_TIER) {
            TIER1_CARD_MAX_COUNT
        } else if (tier == SILVER_CARD_TIER) {
            TIER2_CARD_MAX_COUNT
        } else {
            (0 as u16)
        }
    }

}