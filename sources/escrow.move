/// BotTheHouse Escrow — OneChain (Sui-replica) Move module.
///
/// Lifecycle:
///   1. Server calls `create_game` → shared Game object, emits GameCreated.
///   2. Each player calls `deposit`  → coin locked in Game, emits Deposited.
///   3. Server calls `settle`        → distributes winnings from pot, emits Settled.
///   4. Server calls `cancel`        → refunds all deposits, emits Cancelled.
///
/// Access control:
///   • `GameAdminCap` is minted once in `create_game` and transferred to the caller (server hot-wallet).
///   • Only the holder of the matching `GameAdminCap` may call `settle` or `cancel`.
module bothouse::escrow {
    use sui::object::{Self, UID, ID};
    use sui::transfer;
    use sui::tx_context::{Self, TxContext};
    use sui::coin::{Self, Coin};
    use sui::sui::SUI;
    use sui::table::{Self, Table};
    use sui::event;
    use sui::balance::{Self, Balance};

    // ─── Errors ───────────────────────────────────────────────────────────────

    const EWrongBuyIn: u64        = 1;
    const EAlreadyDeposited: u64  = 2;
    const ENotOpen: u64           = 3;
    const EWrongCap: u64          = 4;
    const EPayoutMismatch: u64    = 5;
    const ENoDeposit: u64         = 6;

    // ─── Status constants ─────────────────────────────────────────────────────

    const STATUS_OPEN: u8      = 0;
    const STATUS_SETTLED: u8   = 1;
    const STATUS_CANCELLED: u8 = 2;

    // ─── Structs ──────────────────────────────────────────────────────────────

    /// Capability object held by the server; required to settle or cancel.
    public struct GameAdminCap has key, store {
        id: UID,
        game_id: ID,
    }

    /// Shared object representing a poker game's escrow state.
    public struct Game has key {
        id: UID,
        /// 16-byte UUID of the game (as vector<u8>)
        game_uuid: vector<u8>,
        /// Buy-in amount in MIST each player must deposit
        buy_in: u64,
        /// Deposits held in escrow (address → balance)
        deposits: Table<address, Balance<SUI>>,
        /// Ordered list of depositors (for cancel iteration)
        depositors: vector<address>,
        /// Total pot in MIST (sum of all deposits minus rake)
        total_pot: u64,
        /// 0 = open, 1 = settled, 2 = cancelled
        status: u8,
        /// SHA-256 hex of the signed result (set on settle)
        result_hash: vector<u8>,
    }

    // ─── Events ───────────────────────────────────────────────────────────────

    public struct GameCreated has copy, drop {
        game_id: ID,
        game_uuid: vector<u8>,
        buy_in: u64,
        admin: address,
    }

    public struct Deposited has copy, drop {
        game_id: ID,
        player: address,
        amount: u64,
    }

    public struct Settled has copy, drop {
        game_id: ID,
        result_hash: vector<u8>,
        rake: u64,
    }

    public struct Cancelled has copy, drop {
        game_id: ID,
    }

    // ─── Entry functions ──────────────────────────────────────────────────────

    /// Create a new game escrow. Caller receives the GameAdminCap.
    public entry fun create_game(
        game_uuid: vector<u8>,
        buy_in: u64,
        ctx: &mut TxContext,
    ) {
        let game_uid = object::new(ctx);
        let game_id = object::uid_to_inner(&game_uid);

        let cap = GameAdminCap {
            id: object::new(ctx),
            game_id,
        };

        let game = Game {
            id: game_uid,
            game_uuid,
            buy_in,
            deposits: table::new(ctx),
            depositors: vector::empty(),
            total_pot: 0,
            status: STATUS_OPEN,
            result_hash: vector::empty(),
        };

        event::emit(GameCreated {
            game_id,
            game_uuid: game.game_uuid,
            buy_in,
            admin: tx_context::sender(ctx),
        });

        transfer::share_object(game);
        transfer::transfer(cap, tx_context::sender(ctx));
    }

    /// Player deposits the exact buy-in amount into the game escrow.
    public entry fun deposit(
        game: &mut Game,
        payment: Coin<SUI>,
        ctx: &mut TxContext,
    ) {
        assert!(game.status == STATUS_OPEN, ENotOpen);

        let amount = coin::value(&payment);
        assert!(amount == game.buy_in, EWrongBuyIn);

        let sender = tx_context::sender(ctx);
        assert!(!table::contains(&game.deposits, sender), EAlreadyDeposited);

        let game_id = object::id(game);
        let bal = coin::into_balance(payment);
        table::add(&mut game.deposits, sender, bal);
        vector::push_back(&mut game.depositors, sender);
        game.total_pot = game.total_pot + amount;

        event::emit(Deposited { game_id, player: sender, amount });
    }

    /// Settle the game: distribute winnings to players, take rake to treasury.
    /// `winners` and `payouts` are parallel vectors; `rake_recipient` receives the rake coin.
    /// Enforces: sum(payouts) + rake == total_pot.
    public entry fun settle(
        cap: &GameAdminCap,
        game: &mut Game,
        winners: vector<address>,
        payouts: vector<u64>,
        rake: u64,
        rake_recipient: address,
        result_hash: vector<u8>,
        ctx: &mut TxContext,
    ) {
        assert!(game.status == STATUS_OPEN, ENotOpen);
        assert!(cap.game_id == object::id(game), EWrongCap);

        // Validate payout sum
        let mut total_out = rake;
        let n = vector::length(&payouts);
        let mut i = 0;
        while (i < n) {
            total_out = total_out + *vector::borrow(&payouts, i);
            i = i + 1;
        };
        assert!(total_out == game.total_pot, EPayoutMismatch);

        // Drain all deposits into one combined balance
        let num_depositors = vector::length(&game.depositors);
        let mut combined = balance::zero<SUI>();
        let mut d = 0;
        while (d < num_depositors) {
            let addr = *vector::borrow(&game.depositors, d);
            let dep_bal = table::remove(&mut game.deposits, addr);
            balance::join(&mut combined, dep_bal);
            d = d + 1;
        };

        // Pay each winner
        let mut j = 0;
        while (j < n) {
            let winner = *vector::borrow(&winners, j);
            let payout = *vector::borrow(&payouts, j);
            if (payout > 0) {
                let win_bal = balance::split(&mut combined, payout);
                let win_coin = coin::from_balance(win_bal, ctx);
                transfer::public_transfer(win_coin, winner);
            };
            j = j + 1;
        };

        // Send rake
        if (rake > 0) {
            let rake_bal = balance::split(&mut combined, rake);
            let rake_coin = coin::from_balance(rake_bal, ctx);
            transfer::public_transfer(rake_coin, rake_recipient);
        };

        game.status = STATUS_SETTLED;
        game.result_hash = result_hash;

        event::emit(Settled {
            game_id: object::id(game),
            result_hash: game.result_hash,
            rake,
        });

        // combined should be empty now
        balance::destroy_zero(combined);
    }

    /// Cancel the game and refund all deposits.
    public entry fun cancel(
        cap: &GameAdminCap,
        game: &mut Game,
        ctx: &mut TxContext,
    ) {
        assert!(game.status == STATUS_OPEN, ENotOpen);
        assert!(cap.game_id == object::id(game), EWrongCap);

        let n = vector::length(&game.depositors);
        let mut i = 0;
        while (i < n) {
            let addr = *vector::borrow(&game.depositors, i);
            let dep_bal = table::remove(&mut game.deposits, addr);
            let refund = coin::from_balance(dep_bal, ctx);
            transfer::public_transfer(refund, addr);
            i = i + 1;
        };

        game.status = STATUS_CANCELLED;
        event::emit(Cancelled { game_id: object::id(game) });
    }

    // ─── View helpers (non-entry) ─────────────────────────────────────────────

    public fun game_buy_in(game: &Game): u64 { game.buy_in }
    public fun game_total_pot(game: &Game): u64 { game.total_pot }
    public fun game_status(game: &Game): u8 { game.status }
    public fun game_result_hash(game: &Game): &vector<u8> { &game.result_hash }

    public fun has_deposited(game: &Game, player: address): bool {
        table::contains(&game.deposits, player)
    }
}
