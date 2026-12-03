// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// @title NereoTermStake — fixed-rate, fixed-term nUSD staking
/// @notice Pick a term (e.g. 7 or 30 days), stake nUSD, get principal + fixed interest back when the
///         term ends. The full interest for the term is set aside from the reward reserve at the
///         moment you stake, so every accepted stake is fully paid for. If the reserve can't cover
///         a new stake's interest, the stake is refused.
/// @dev    Interest stops at maturity. The owner can fund the reserve, withdraw only the
///         *unallocated* part of it, add/disable terms and pause new stakes. Withdrawals of matured
///         positions can never be paused, and the owner can never touch principal or allocated interest.
contract NereoTermStake is Ownable2Step, ReentrancyGuard {
    using SafeERC20 for IERC20;

    uint256 public constant YEAR = 365 days;
    uint256 public constant BPS = 10_000;
    uint256 public constant MAX_APR_BPS = 5_000; // 50%
    uint256 public constant MAX_DURATION = 365 days;

    struct Term {
        uint64 duration;
        uint32 aprBps;
        bool active;
    }

    struct Position {
        address owner;
        uint32 termId;
        uint32 aprBps;
        uint64 start;
        uint64 end;
        bool closed;
        uint256 amount;
        uint256 interest;
    }

    IERC20 public immutable nusd;

    Term[] public terms;
    Position[] public positions;
    mapping(address => uint256[]) internal _positionsOf;

    uint256 public rewardReserve; // unallocated nUSD available to pay future interest
    uint256 public totalPrincipal; // principal of open positions
    uint256 public totalCommitted; // interest promised to open positions
    bool public stakingPaused;

    event TermSet(uint256 indexed termId, uint64 duration, uint32 aprBps, bool active);
    event Funded(address indexed from, uint256 amount);
    event ReserveWithdrawn(address indexed to, uint256 amount);
    event Staked(address indexed user, uint256 indexed id, uint256 termId, uint256 amount, uint256 interest, uint64 end);
    event Withdrawn(address indexed user, uint256 indexed id, uint256 amount, uint256 interest);
    event StakingPaused(bool paused);
    event Rescued(address indexed token, address indexed to, uint256 amount);

    error StakingIsPaused();
    error BadTerm();
    error ZeroAmount();
    error ReserveTooLow(uint256 needed, uint256 available);
    error NotOwner();
    error NotMatured(uint64 end);
    error AlreadyClosed();
    error CannotRescueNusd();

    constructor(IERC20 nusd_, address owner_) Ownable(owner_) {
        nusd = nusd_;
        _addTerm(7 days, 370); // 3.70%
        _addTerm(30 days, 550); // 5.50%
    }

    // ---------------------------------------------------------------- views

    function termCount() external view returns (uint256) {
        return terms.length;
    }

    function positionCount() external view returns (uint256) {
        return positions.length;
    }

    function positionsOf(address user) external view returns (uint256[] memory) {
        return _positionsOf[user];
    }

    /// Interest a stake of `amount` would earn on `termId`.
    function quote(uint256 termId, uint256 amount) public view returns (uint256) {
        Term memory t = terms[termId];
        return (amount * t.aprBps * t.duration) / (BPS * YEAR);
    }

    /// Largest stake the reserve can still cover on `termId`.
    function capacity(uint256 termId) external view returns (uint256) {
        Term memory t = terms[termId];
        if (!t.active || stakingPaused) return 0;
        return (rewardReserve * BPS * YEAR) / (uint256(t.aprBps) * t.duration);
    }

    // ---------------------------------------------------------------- users

    function stake(uint256 termId, uint256 amount) external nonReentrant returns (uint256 id) {
        if (stakingPaused) revert StakingIsPaused();
        if (termId >= terms.length || !terms[termId].active) revert BadTerm();
        if (amount == 0) revert ZeroAmount();

        Term memory t = terms[termId];
        uint256 interest = quote(termId, amount);
        if (interest > rewardReserve) revert ReserveTooLow(interest, rewardReserve);

        rewardReserve -= interest;
        totalCommitted += interest;
        totalPrincipal += amount;

        uint64 end = uint64(block.timestamp) + t.duration;
        id = positions.length;
        positions.push(
            Position({
                owner: msg.sender,
                termId: uint32(termId),
                aprBps: t.aprBps,
                start: uint64(block.timestamp),
                end: end,
                closed: false,
                amount: amount,
                interest: interest
            })
        );
        _positionsOf[msg.sender].push(id);

        nusd.safeTransferFrom(msg.sender, address(this), amount);
        emit Staked(msg.sender, id, termId, amount, interest, end);
    }

    /// Principal + interest of a matured position, to its owner.
    function withdraw(uint256 id) external nonReentrant {
        Position storage p = positions[id];
        if (p.owner != msg.sender) revert NotOwner();
        if (p.closed) revert AlreadyClosed();
        if (block.timestamp < p.end) revert NotMatured(p.end);

        p.closed = true;
        totalPrincipal -= p.amount;
        totalCommitted -= p.interest;

        nusd.safeTransfer(msg.sender, p.amount + p.interest);
        emit Withdrawn(msg.sender, id, p.amount, p.interest);
    }

    // ---------------------------------------------------------------- reserve

    /// Anyone may top up the reward reserve.
    function fund(uint256 amount) external nonReentrant {
        if (amount == 0) revert ZeroAmount();
        rewardReserve += amount;
        nusd.safeTransferFrom(msg.sender, address(this), amount);
        emit Funded(msg.sender, amount);
    }

    /// Owner takes back reserve that no position has been promised.
    function withdrawReserve(address to, uint256 amount) external onlyOwner nonReentrant {
        if (amount > rewardReserve) revert ReserveTooLow(amount, rewardReserve);
        rewardReserve -= amount;
        nusd.safeTransfer(to, amount);
        emit ReserveWithdrawn(to, amount);
    }

    /// nUSD sent here directly (not via fund) is added to the reserve instead of being stuck.
    function skim() external {
        uint256 accounted = totalPrincipal + totalCommitted + rewardReserve;
        uint256 bal = nusd.balanceOf(address(this));
        if (bal > accounted) {
            rewardReserve += bal - accounted;
            emit Funded(address(0), bal - accounted);
        }
    }

    // ---------------------------------------------------------------- admin

    /// Add a term. Existing positions keep the rate they staked at.
    function addTerm(uint64 duration, uint32 aprBps) external onlyOwner {
        _addTerm(duration, aprBps);
    }

    /// Change a term's rate or switch it on/off. Only affects new stakes.
    function setTerm(uint256 termId, uint32 aprBps, bool active) external onlyOwner {
        if (termId >= terms.length || aprBps == 0 || aprBps > MAX_APR_BPS) revert BadTerm();
        terms[termId].aprBps = aprBps;
        terms[termId].active = active;
        emit TermSet(termId, terms[termId].duration, aprBps, active);
    }

    function setStakingPaused(bool p) external onlyOwner {
        stakingPaused = p;
        emit StakingPaused(p);
    }

    /// Tokens sent here by mistake. nUSD can only leave via withdraw / withdrawReserve.
    function rescue(IERC20 token, address to, uint256 amount) external onlyOwner {
        if (address(token) == address(nusd)) revert CannotRescueNusd();
        token.safeTransfer(to, amount);
        emit Rescued(address(token), to, amount);
    }

    function renounceOwnership() public pure override {
        revert();
    }

    function _addTerm(uint64 duration, uint32 aprBps) internal {
        if (duration == 0 || duration > MAX_DURATION || aprBps == 0 || aprBps > MAX_APR_BPS) revert BadTerm();
        terms.push(Term({duration: duration, aprBps: aprBps, active: true}));
        emit TermSet(terms.length - 1, duration, aprBps, true);
    }
}
