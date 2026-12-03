// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {NUSD} from "../src/NUSD.sol";
import {NUSDMinter} from "../src/NUSDMinter.sol";

contract MockUSDC is ERC20 {
    constructor() ERC20("USD Coin", "USDC") {}

    function decimals() public pure override returns (uint8) {
        return 6;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

contract NUSDMinterTest is Test {
    MockUSDC usdc;
    NUSD nusd;
    NUSDMinter minter;

    address owner = makeAddr("owner");
    address feeTo = makeAddr("feeTo");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");

    function setUp() public {
        usdc = new MockUSDC();
        nusd = new NUSD(owner);
        minter = new NUSDMinter(IERC20(address(usdc)), nusd, owner, feeTo);
        vm.prank(owner);
        nusd.setMinter(address(minter));

        usdc.mint(alice, 1_000_000e6);
        vm.startPrank(alice);
        usdc.approve(address(minter), type(uint256).max);
        nusd.approve(address(minter), type(uint256).max);
        vm.stopPrank();
    }

    // ----------------------------------------------------------- basics

    function test_metadata() public view {
        assertEq(nusd.name(), "NEREO USD");
        assertEq(nusd.symbol(), "nUSD");
        assertEq(nusd.decimals(), 18);
        assertEq(minter.scale(), 1e12);
    }

    function test_mint_oneToOne() public {
        vm.prank(alice);
        uint256 out = minter.mint(100e6, alice, 0);
        assertEq(out, 100e18);
        assertEq(nusd.balanceOf(alice), 100e18);
        assertEq(usdc.balanceOf(address(minter)), 100e6);
        assertEq(minter.reserves(), 100e6);
    }

    function test_redeem_oneToOne() public {
        vm.startPrank(alice);
        minter.mint(100e6, alice, 0);
        uint256 out = minter.redeem(40e18, bob, 0);
        vm.stopPrank();
        assertEq(out, 40e6);
        assertEq(usdc.balanceOf(bob), 40e6);
        assertEq(nusd.balanceOf(alice), 60e18);
        assertEq(nusd.totalSupply(), 60e18);
    }

    function test_redeem_dustRoundsDown() public {
        vm.startPrank(alice);
        minter.mint(1e6, alice, 0);
        uint256 out = minter.redeem(1e18 - 1, alice, 0); // just under 1 USDC
        vm.stopPrank();
        assertEq(out, 999_999); // floor
        assertGe(minter.reserves() * 1e12, nusd.totalSupply());
    }

    // ------------------------------------------------------------- fees

    function test_fees() public {
        vm.prank(owner);
        minter.setFees(10, 20); // 0.10% mint, 0.20% redeem

        vm.prank(alice);
        uint256 out = minter.mint(1_000e6, alice, 0);
        assertEq(out, 999e18); // 1 USDC fee
        assertEq(minter.accruedFees(), 1e6);

        vm.prank(alice);
        uint256 back = minter.redeem(500e18, alice, 0);
        assertEq(back, 499e6); // 1 USDC fee
        assertEq(minter.accruedFees(), 2e6);

        minter.withdrawFees();
        assertEq(usdc.balanceOf(feeTo), 2e6);
        assertEq(minter.accruedFees(), 0);
        assertGe(minter.reserves() * 1e12, nusd.totalSupply());
    }

    function test_feeCap() public {
        vm.prank(owner);
        vm.expectRevert(NUSDMinter.FeeTooHigh.selector);
        minter.setFees(101, 0);
    }

    function test_slippageGuard() public {
        vm.prank(owner);
        minter.setFees(100, 0);
        vm.prank(alice);
        vm.expectRevert(NUSDMinter.InsufficientOutput.selector);
        minter.mint(100e6, alice, 100e18);
    }

    // --------------------------------------------------------- controls

    function test_cap() public {
        vm.prank(owner);
        minter.setMintCap(50e18);
        vm.startPrank(alice);
        minter.mint(50e6, alice, 0);
        vm.expectRevert(NUSDMinter.CapExceeded.selector);
        minter.mint(1e6, alice, 0);
        vm.stopPrank();
    }

    function test_pauseBlocksMintNotRedeem() public {
        vm.prank(alice);
        minter.mint(10e6, alice, 0);
        vm.prank(owner);
        minter.pause();

        vm.prank(alice);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        minter.mint(1e6, alice, 0);

        vm.prank(alice);
        minter.redeem(5e18, alice, 0); // still works

        vm.prank(owner);
        minter.setRedeemPaused(true);
        vm.prank(alice);
        vm.expectRevert(NUSDMinter.RedeemPaused.selector);
        minter.redeem(1e18, alice, 0);
    }

    function test_onlyOwnerAdmin() public {
        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        minter.setFees(1, 1);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        minter.pause();
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        nusd.setMinter(alice);
        vm.stopPrank();
    }

    function test_onlyMinterMints() public {
        vm.prank(alice);
        vm.expectRevert(NUSD.NotMinter.selector);
        nusd.mint(alice, 1e18);
    }

    function test_rescueCannotTouchReserves() public {
        vm.prank(alice);
        minter.mint(10e6, alice, 0);
        vm.startPrank(owner);
        vm.expectRevert(NUSDMinter.ProtectedToken.selector);
        minter.rescue(IERC20(address(usdc)), owner, 1);
        vm.expectRevert(NUSDMinter.ProtectedToken.selector);
        minter.rescue(IERC20(address(nusd)), owner, 1);
        vm.stopPrank();
    }

    function test_redeemNeedsAllowance() public {
        vm.prank(alice);
        minter.mint(10e6, bob, 0);
        vm.prank(bob); // bob never approved the minter for nUSD
        vm.expectRevert();
        minter.redeem(1e18, bob, 0);
    }

    // ------------------------------------------------------------- fuzz

    /// Backing never drops below supply, whatever the fees and order of actions.
    function testFuzz_alwaysFullyBacked(uint96 a, uint96 b, uint16 mf, uint16 rf) public {
        mf = uint16(bound(mf, 0, 100));
        rf = uint16(bound(rf, 0, 100));
        vm.prank(owner);
        minter.setFees(mf, rf);

        uint256 depositAmt = bound(uint256(a), 2, 1_000_000e6);
        vm.prank(alice);
        try minter.mint(depositAmt, alice, 0) {} catch {
            return; // amount too small after fee
        }
        uint256 bal = nusd.balanceOf(alice);
        uint256 redeemAmt = bound(uint256(b), 0, bal);
        if (redeemAmt >= 1e12) {
            vm.prank(alice);
            try minter.redeem(redeemAmt, alice, 0) {} catch {}
        }
        assertGe(minter.reserves() * minter.scale(), nusd.totalSupply());
    }
}
