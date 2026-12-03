// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {NUSD} from "./NUSD.sol";

/// @title NUSDMinter — USDC <-> nUSD peg module
/// @notice Deposit USDC, receive nUSD 1:1 (minus an optional fee). Return nUSD, get USDC back.
///         Every nUSD in circulation is backed by USDC held in this contract.
/// @dev Design choices that keep users safe:
///      - The owner can NOT move user reserves. Only accrued fees can be withdrawn.
///      - Fees are capped at MAX_FEE_BPS (1%).
///      - Rounding always favours the reserve, so backing never drops below supply.
///      - Pausing stops new mints; redemptions can be paused separately for emergencies.
contract NUSDMinter is Ownable2Step, Pausable, ReentrancyGuard {
    using SafeERC20 for IERC20;

    uint256 public constant BPS = 10_000;
    uint256 public constant MAX_FEE_BPS = 100; // 1%

    IERC20 public immutable usdc;
    NUSD public immutable nusd;
    /// @dev 10 ** (18 - usdc decimals); 1e12 for 6-decimal USDC.
    uint256 public immutable scale;

    uint16 public mintFeeBps;
    uint16 public redeemFeeBps;
    /// @notice Max nUSD that may exist through this module (18 decimals). 0 = no cap.
    uint256 public mintCap;
    /// @notice USDC fees collected and not yet withdrawn (6 decimals).
    uint256 public accruedFees;
    address public feeRecipient;
    bool public redeemPaused;

    event Minted(address indexed sender, address indexed receiver, uint256 usdcIn, uint256 nusdOut, uint256 fee);
    event Redeemed(address indexed sender, address indexed receiver, uint256 nusdIn, uint256 usdcOut, uint256 fee);
    event FeesSet(uint16 mintFeeBps, uint16 redeemFeeBps);
    event MintCapSet(uint256 cap);
    event FeeRecipientSet(address recipient);
    event FeesWithdrawn(address indexed to, uint256 amount);
    event RedeemPausedSet(bool paused);

    error ZeroAmount();
    error ZeroAddress();
    error FeeTooHigh();
    error CapExceeded();
    error RedeemPaused();
    error UnsupportedDecimals();
    error ProtectedToken();
    error InsufficientOutput();

    constructor(IERC20 usdc_, NUSD nusd_, address owner_, address feeRecipient_) Ownable(owner_) {
        if (address(usdc_) == address(0) || address(nusd_) == address(0) || feeRecipient_ == address(0)) {
            revert ZeroAddress();
        }
        uint8 d = IERC20Metadata(address(usdc_)).decimals();
        if (d > 18) revert UnsupportedDecimals();
        usdc = usdc_;
        nusd = nusd_;
        scale = uint256(10) ** (18 - d);
        feeRecipient = feeRecipient_;
    }

    // ------------------------------------------------------------------ views

    /// @notice nUSD received for `usdcIn` USDC.
    function previewMint(uint256 usdcIn) public view returns (uint256 nusdOut, uint256 fee) {
        fee = (usdcIn * mintFeeBps + BPS - 1) / BPS; // round fee up
        nusdOut = (usdcIn - fee) * scale;
    }

    /// @notice USDC received for `nusdIn` nUSD.
    function previewRedeem(uint256 nusdIn) public view returns (uint256 usdcOut, uint256 fee) {
        uint256 gross = nusdIn / scale; // round down
        fee = (gross * redeemFeeBps + BPS - 1) / BPS; // round fee up
        usdcOut = gross - fee;
    }

    /// @notice USDC that backs circulating nUSD (excludes fees owed to the protocol).
    function reserves() public view returns (uint256) {
        return usdc.balanceOf(address(this)) - accruedFees;
    }

    // ------------------------------------------------------------- user flows

    /// @notice Deposit `usdcIn` USDC and mint nUSD to `receiver`.
    /// @param minNusdOut Slippage guard in case fees change between quote and execution.
    function mint(uint256 usdcIn, address receiver, uint256 minNusdOut)
        external
        nonReentrant
        whenNotPaused
        returns (uint256 nusdOut)
    {
        if (usdcIn == 0) revert ZeroAmount();
        if (receiver == address(0)) revert ZeroAddress();
        uint256 fee;
        (nusdOut, fee) = previewMint(usdcIn);
        if (nusdOut == 0 || nusdOut < minNusdOut) revert InsufficientOutput();
        if (mintCap != 0 && nusd.totalSupply() + nusdOut > mintCap) revert CapExceeded();

        usdc.safeTransferFrom(msg.sender, address(this), usdcIn);
        accruedFees += fee;
        nusd.mint(receiver, nusdOut);

        emit Minted(msg.sender, receiver, usdcIn, nusdOut, fee);
    }

    /// @notice Burn `nusdIn` nUSD from the caller and send USDC to `receiver`.
    /// @dev Caller must approve this contract for `nusdIn` nUSD.
    function redeem(uint256 nusdIn, address receiver, uint256 minUsdcOut)
        external
        nonReentrant
        returns (uint256 usdcOut)
    {
        if (redeemPaused) revert RedeemPaused();
        if (nusdIn == 0) revert ZeroAmount();
        if (receiver == address(0)) revert ZeroAddress();
        uint256 fee;
        (usdcOut, fee) = previewRedeem(nusdIn);
        if (usdcOut == 0 || usdcOut < minUsdcOut) revert InsufficientOutput();

        nusd.burnFrom(msg.sender, nusdIn);
        accruedFees += fee;
        usdc.safeTransfer(receiver, usdcOut);

        emit Redeemed(msg.sender, receiver, nusdIn, usdcOut, fee);
    }

    // ------------------------------------------------------------------ admin

    function setFees(uint16 mintFeeBps_, uint16 redeemFeeBps_) external onlyOwner {
        if (mintFeeBps_ > MAX_FEE_BPS || redeemFeeBps_ > MAX_FEE_BPS) revert FeeTooHigh();
        mintFeeBps = mintFeeBps_;
        redeemFeeBps = redeemFeeBps_;
        emit FeesSet(mintFeeBps_, redeemFeeBps_);
    }

    function setMintCap(uint256 cap) external onlyOwner {
        mintCap = cap;
        emit MintCapSet(cap);
    }

    function setFeeRecipient(address recipient) external onlyOwner {
        if (recipient == address(0)) revert ZeroAddress();
        feeRecipient = recipient;
        emit FeeRecipientSet(recipient);
    }

    /// @notice Send accrued fees to the fee recipient. Reserves can never be touched.
    function withdrawFees() external nonReentrant {
        uint256 amount = accruedFees;
        if (amount == 0) revert ZeroAmount();
        accruedFees = 0;
        usdc.safeTransfer(feeRecipient, amount);
        emit FeesWithdrawn(feeRecipient, amount);
    }

    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }

    function setRedeemPaused(bool paused_) external onlyOwner {
        redeemPaused = paused_;
        emit RedeemPausedSet(paused_);
    }

    /// @notice Return tokens sent here by mistake. USDC and nUSD are excluded.
    function rescue(IERC20 token, address to, uint256 amount) external onlyOwner {
        if (address(token) == address(usdc) || address(token) == address(nusd)) revert ProtectedToken();
        if (to == address(0)) revert ZeroAddress();
        token.safeTransfer(to, amount);
    }
}
