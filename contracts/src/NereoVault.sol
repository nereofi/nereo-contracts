// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC4626} from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

/// @title NereoVault — staked nUSD (ERC-4626)
/// @notice Deposit nUSD, receive vault shares. Yield is real nUSD that the owner (treasury) sends
///         in with {addRewards}; it vests linearly over {VESTING_PERIOD} so the share price rises
///         smoothly and nobody can jump in just before a top-up and take it.
///         With `lockDuration > 0` (the Boost vault) each depositor waits that long after their
///         last deposit before withdrawing, and shares cannot be transferred.
/// @dev    Withdrawals can never be paused. The owner can only: pause new deposits, add rewards,
///         and rescue tokens that are not nUSD. The owner cannot touch depositors' nUSD.
contract NereoVault is ERC4626, Ownable2Step {
    using SafeERC20 for IERC20;

    uint256 public constant VESTING_PERIOD = 7 days;
    uint256 public constant MAX_LOCK = 365 days;

    /// Seconds a depositor waits after their last deposit before they can withdraw (0 = none).
    uint256 public immutable lockDuration;

    /// Rewards in the current vesting stream and when it started.
    uint256 public vestingAmount;
    uint256 public lastDistribution;

    bool public depositsPaused;

    mapping(address => uint256) public lastDepositAt;

    event RewardsAdded(uint256 amount, uint256 newVestingAmount);
    event DepositsPaused(bool paused);
    event Rescued(address indexed token, address indexed to, uint256 amount);

    error DepositsArePaused();
    error Locked(uint256 unlocksAt);
    error LockTooLong();
    error ZeroAmount();
    error CannotRescueAsset();
    error NonTransferable();
    error ReceiverMustBeCaller();

    constructor(IERC20 nusd, string memory name_, string memory symbol_, address owner_, uint256 lockDuration_)
        ERC20(name_, symbol_)
        ERC4626(nusd)
        Ownable(owner_)
    {
        if (lockDuration_ > MAX_LOCK) revert LockTooLong();
        lockDuration = lockDuration_;
    }

    // ---------------------------------------------------------------- yield

    /// nUSD still vesting from the last {addRewards}.
    function unvestedAmount() public view returns (uint256) {
        uint256 elapsed = block.timestamp - lastDistribution;
        if (elapsed >= VESTING_PERIOD) return 0;
        return Math.mulDiv(vestingAmount, VESTING_PERIOD - elapsed, VESTING_PERIOD);
    }

    /// nUSD per second currently vesting into the vault (0 when nothing is streaming).
    function rewardRate() external view returns (uint256) {
        if (block.timestamp - lastDistribution >= VESTING_PERIOD) return 0;
        return vestingAmount / VESTING_PERIOD;
    }

    /// Everything the vault holds minus what has not vested yet.
    function totalAssets() public view override returns (uint256) {
        return IERC20(asset()).balanceOf(address(this)) - unvestedAmount();
    }

    /// Owner sends `amount` nUSD as yield. Anything still unvested rolls into the new stream.
    function addRewards(uint256 amount) external onlyOwner {
        if (amount == 0) revert ZeroAmount();
        uint256 newVesting = unvestedAmount() + amount;
        vestingAmount = newVesting;
        lastDistribution = block.timestamp;
        IERC20(asset()).safeTransferFrom(msg.sender, address(this), amount);
        emit RewardsAdded(amount, newVesting);
    }

    // ---------------------------------------------------------------- locks

    function unlocksAt(address account) public view returns (uint256) {
        return lockDuration == 0 ? 0 : lastDepositAt[account] + lockDuration;
    }

    function maxDeposit(address) public view override returns (uint256) {
        return depositsPaused ? 0 : type(uint256).max;
    }

    function maxMint(address) public view override returns (uint256) {
        return depositsPaused ? 0 : type(uint256).max;
    }

    function maxWithdraw(address owner_) public view override returns (uint256) {
        return block.timestamp < unlocksAt(owner_) ? 0 : super.maxWithdraw(owner_);
    }

    function maxRedeem(address owner_) public view override returns (uint256) {
        return block.timestamp < unlocksAt(owner_) ? 0 : super.maxRedeem(owner_);
    }

    function _deposit(address caller, address receiver, uint256 assets, uint256 shares) internal override {
        if (depositsPaused) revert DepositsArePaused();
        if (assets == 0 || shares == 0) revert ZeroAmount();
        if (lockDuration != 0) {
            // Stops anyone from resetting someone else's lock with a dust deposit.
            if (receiver != caller) revert ReceiverMustBeCaller();
            lastDepositAt[receiver] = block.timestamp;
        }
        super._deposit(caller, receiver, assets, shares);
    }

    function _withdraw(address caller, address receiver, address owner_, uint256 assets, uint256 shares)
        internal
        override
    {
        uint256 until = unlocksAt(owner_);
        if (block.timestamp < until) revert Locked(until);
        super._withdraw(caller, receiver, owner_, assets, shares);
    }

    /// Locked vault shares cannot move between wallets (that would dodge the lock).
    function _update(address from, address to, uint256 value) internal override {
        if (lockDuration != 0 && from != address(0) && to != address(0)) revert NonTransferable();
        super._update(from, to, value);
    }

    /// Virtual shares make the first-depositor inflation attack uneconomic.
    function _decimalsOffset() internal pure override returns (uint8) {
        return 6;
    }

    // ---------------------------------------------------------------- admin

    function setDepositsPaused(bool p) external onlyOwner {
        depositsPaused = p;
        emit DepositsPaused(p);
    }

    /// Recover tokens sent here by mistake. nUSD (depositors' funds and rewards) can never leave this way.
    function rescue(IERC20 token, address to, uint256 amount) external onlyOwner {
        if (address(token) == asset()) revert CannotRescueAsset();
        token.safeTransfer(to, amount);
        emit Rescued(address(token), to, amount);
    }

    /// Renouncing would strand the reward stream; disabled.
    function renounceOwnership() public pure override {
        revert();
    }
}
