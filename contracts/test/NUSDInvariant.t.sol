// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {NUSD} from "../src/NUSD.sol";
import {NUSDMinter} from "../src/NUSDMinter.sol";

contract MockUSDC6 is ERC20 {
    constructor() ERC20("USD Coin", "USDC") {}

    function decimals() public pure override returns (uint8) {
        return 6;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

/// Random users mint, redeem and transfer; the owner changes fees, caps and pauses;
/// anyone withdraws fees. The invariants below must hold after every call.
contract Handler is Test {
    MockUSDC6 public usdc;
    NUSD public nusd;
    NUSDMinter public minter;
    address public owner;
    address[] public users;

    uint256 public mintedUsdc; // USDC pulled in by mint
    uint256 public paidUsdc; // USDC paid out by redeem
    uint256 public feesOut; // fees withdrawn

    constructor(MockUSDC6 u, NUSD n, NUSDMinter m, address o) {
        usdc = u;
        nusd = n;
        minter = m;
        owner = o;
        for (uint256 i; i < 4; i++) {
            address a = makeAddr(string(abi.encodePacked("user", i)));
            users.push(a);
            usdc.mint(a, 10_000_000e6);
            vm.startPrank(a);
            usdc.approve(address(minter), type(uint256).max);
            nusd.approve(address(minter), type(uint256).max);
            vm.stopPrank();
        }
    }

    function mint(uint256 who, uint256 amount) external {
        address a = users[who % users.length];
        amount = bound(amount, 1, 1_000_000e6);
        vm.prank(a);
        try minter.mint(amount, a, 0) {
            mintedUsdc += amount;
        } catch {}
    }

    function redeem(uint256 who, uint256 amount) external {
        address a = users[who % users.length];
        uint256 bal = nusd.balanceOf(a);
        if (bal == 0) return;
        amount = bound(amount, 1, bal);
        vm.prank(a);
        try minter.redeem(amount, a, 0) returns (uint256 out) {
            paidUsdc += out;
        } catch {}
    }

    function transfer(uint256 from, uint256 to, uint256 amount) external {
        address a = users[from % users.length];
        address b = users[to % users.length];
        uint256 bal = nusd.balanceOf(a);
        if (bal == 0) return;
        amount = bound(amount, 0, bal);
        vm.prank(a);
        nusd.transfer(b, amount);
    }

    function setFees(uint16 mf, uint16 rf) external {
        mf = uint16(bound(mf, 0, 100));
        rf = uint16(bound(rf, 0, 100));
        vm.prank(owner);
        minter.setFees(mf, rf);
    }

    function setCap(uint256 cap) external {
        cap = bound(cap, 0, 50_000_000e18);
        vm.prank(owner);
        minter.setMintCap(cap);
    }

    function togglePause(bool p) external {
        vm.startPrank(owner);
        if (p && !minter.paused()) minter.pause();
        else if (!p && minter.paused()) minter.unpause();
        vm.stopPrank();
    }

    function withdrawFees() external {
        uint256 f = minter.accruedFees();
        if (f == 0) return;
        minter.withdrawFees();
        feesOut += f;
    }

    function donate(uint256 amount) external {
        amount = bound(amount, 0, 1_000e6);
        usdc.mint(address(minter), amount); // someone sends USDC directly
    }
}

contract NUSDInvariantTest is Test {
    MockUSDC6 usdc;
    NUSD nusd;
    NUSDMinter minter;
    Handler handler;
    address owner = makeAddr("owner");

    function setUp() public {
        usdc = new MockUSDC6();
        nusd = new NUSD(owner);
        minter = new NUSDMinter(IERC20(address(usdc)), nusd, owner, makeAddr("fees"));
        vm.prank(owner);
        nusd.setMinter(address(minter));
        handler = new Handler(usdc, nusd, minter, owner);
        targetContract(address(handler));
    }

    /// Every nUSD is backed by at least 1 USDC (6 dp) in the reserve.
    function invariant_fullyBacked() public view {
        assertGe(minter.reserves() * minter.scale(), nusd.totalSupply());
    }

    /// The contract always holds the fees it owes.
    function invariant_feesCovered() public view {
        assertGe(usdc.balanceOf(address(minter)), minter.accruedFees());
    }

    /// Only the minter path changes supply: no nUSD without USDC.
    function invariant_supplyNeverExceedsDeposits() public view {
        assertLe(nusd.totalSupply(), handler.mintedUsdc() * 1e12);
    }

    /// USDC out (redeems + fee withdrawals) never exceeds USDC in.
    function invariant_noValueLeak() public view {
        assertLe(handler.paidUsdc() + handler.feesOut(), handler.mintedUsdc());
    }
}
