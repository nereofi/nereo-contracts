// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {NereoVault} from "../src/NereoVault.sol";

contract MockNUSD18 is ERC20 {
    constructor() ERC20("NEREO USD", "nUSD") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

/// Users deposit, withdraw, redeem and transfer; the owner adds rewards and pauses; time moves.
contract VaultHandler is Test {
    MockNUSD18 public nusd;
    NereoVault public vault;
    address public owner;
    address[] public users;

    uint256 public lastPrice; // assets per 1e24 shares, should never fall
    bool public priceFell;

    constructor(MockNUSD18 n, NereoVault v, address o) {
        nusd = n;
        vault = v;
        owner = o;
        for (uint256 i; i < 4; i++) {
            address a = makeAddr(string(abi.encodePacked("vuser", i)));
            users.push(a);
            nusd.mint(a, 10_000_000e18);
            vm.prank(a);
            nusd.approve(address(vault), type(uint256).max);
        }
        nusd.mint(owner, 100_000_000e18);
        vm.prank(owner);
        nusd.approve(address(vault), type(uint256).max);
        lastPrice = vault.convertToAssets(1e24);
    }

    modifier checkPrice() {
        _;
        uint256 p = vault.convertToAssets(1e24);
        if (p < lastPrice) priceFell = true;
        lastPrice = p;
    }

    function deposit(uint256 who, uint256 amount) external checkPrice {
        address a = users[who % users.length];
        amount = bound(amount, 1, 1_000_000e18);
        vm.prank(a);
        try vault.deposit(amount, a) {} catch {}
    }

    function redeem(uint256 who, uint256 shares) external checkPrice {
        address a = users[who % users.length];
        uint256 max = vault.maxRedeem(a);
        if (max == 0) return;
        shares = bound(shares, 1, max);
        vm.prank(a);
        try vault.redeem(shares, a, a) {} catch {}
    }

    function withdraw(uint256 who, uint256 assets) external checkPrice {
        address a = users[who % users.length];
        uint256 max = vault.maxWithdraw(a);
        if (max == 0) return;
        assets = bound(assets, 1, max);
        vm.prank(a);
        try vault.withdraw(assets, a, a) {} catch {}
    }

    function addRewards(uint256 amount) external checkPrice {
        amount = bound(amount, 1, 100_000e18);
        vm.prank(owner);
        vault.addRewards(amount);
    }

    function warp(uint256 secs) external checkPrice {
        vm.warp(block.timestamp + bound(secs, 1, 10 days));
    }

    function pause(bool p) external checkPrice {
        vm.prank(owner);
        vault.setDepositsPaused(p);
    }

    function usersLength() external view returns (uint256) {
        return users.length;
    }
}

contract NereoVaultInvariantTest is Test {
    MockNUSD18 nusd;
    NereoVault core;
    NereoVault boost;
    VaultHandler hCore;
    VaultHandler hBoost;

    function setUp() public {
        vm.warp(1_700_000_000);
        address owner = makeAddr("owner");
        nusd = new MockNUSD18();
        core = new NereoVault(IERC20(address(nusd)), "Staked nUSD", "snUSD", owner, 0);
        boost = new NereoVault(IERC20(address(nusd)), "Boosted nUSD", "bnUSD", owner, 3 days);
        hCore = new VaultHandler(nusd, core, owner);
        hBoost = new VaultHandler(nusd, boost, owner);
        targetContract(address(hCore));
        targetContract(address(hBoost));
    }

    /// The vault can always pay every share at the current price.
    function invariant_solvent() public view {
        _solvent(core);
        _solvent(boost);
    }

    function _solvent(NereoVault v) internal view {
        assertLe(v.totalAssets(), nusd.balanceOf(address(v)));
        assertLe(v.convertToAssets(v.totalSupply()), v.totalAssets());
    }

    /// Unvested rewards never exceed what the vault holds.
    function invariant_unvestedBacked() public view {
        assertLe(core.unvestedAmount(), nusd.balanceOf(address(core)));
        assertLe(boost.unvestedAmount(), nusd.balanceOf(address(boost)));
    }

    /// Share price never goes down.
    function invariant_priceNeverFalls() public view {
        assertFalse(hCore.priceFell());
        assertFalse(hBoost.priceFell());
    }

    /// Every holder whose lock has passed can redeem everything they own.
    function invariant_unlockedCanExit() public view {
        _canExit(core, hCore);
        _canExit(boost, hBoost);
    }

    function _canExit(NereoVault v, VaultHandler h) internal view {
        for (uint256 i; i < h.usersLength(); i++) {
            address a = h.users(i);
            if (block.timestamp >= v.unlocksAt(a)) assertEq(v.maxRedeem(a), v.balanceOf(a));
        }
    }
}
