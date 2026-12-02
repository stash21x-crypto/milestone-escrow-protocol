// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ReentrancyGuard} from "../lib/openzeppelin-contracts/contracts/utils/ReentrancyGuard.sol";

/// @title MilestoneEscrow
/// @notice An ETH escrow for an ordered set of fixed-value milestones.
/// @dev The client funds all milestones upfront. Each approved milestone pays its fixed tranche.
contract MilestoneEscrow is ReentrancyGuard {
    /// @notice Lifecycle state for an individual milestone.
    enum MilestoneStatus {
        Pending,
        Submitted,
        Disputed,
        Released,
        Refunded,
        Settled
    }

    /// @notice Funding and work state for a milestone.
    struct Milestone {
        uint128 amount;
        MilestoneStatus status;
        bytes32 workHash;
        uint64 submittedAt;
        uint128 contractorAward;
    }

    /// @notice Maximum number of milestones supported by one escrow.
    uint256 public constant MAX_MILESTONES = 32;

    /// @notice Address authorized to fund, approve work, and cancel unreleased work.
    address public immutable client;
    /// @notice Address that receives approved milestone payments.
    address payable public immutable contractor;
    /// @notice Immutable dispute resolver; disputed funds remain locked if this address disappears.
    address public immutable resolver;
    /// @notice Time the client has to review submitted work before permissionless finalization.
    uint64 public immutable reviewPeriod;
    /// @notice Exact total amount required to fund the escrow.
    uint256 public immutable totalAmount;
    /// @notice Number of milestones fixed at deployment.
    uint256 public immutable milestoneCount;

    /// @notice Whether the required funding has been deposited.
    bool public funded;
    /// @notice Whether unreleased milestones have been refunded.
    bool public cancelled;
    /// @notice ID of the next milestone that may be submitted or approved.
    uint256 public nextMilestoneId;
    /// @notice Total amount paid to the contractor.
    uint256 public releasedAmount;
    /// @notice Total amount refunded to the client.
    uint256 public refundedAmount;

    /// @notice Returns the milestone data at a given index.
    mapping(uint256 milestoneId => Milestone milestone) public milestones;
    /// @notice ETH credited to each recipient and available for withdrawal.
    mapping(address account => uint256 amount) public pendingWithdrawals;

    error ZeroAddress();
    error SameParty();
    error EmptyMilestones();
    error TooManyMilestones();
    error InvalidMilestoneAmount();
    error NotClient();
    error NotContractor();
    error NotFunded();
    error AlreadyFunded();
    error IncorrectPayment();
    error InvalidMilestoneId();
    error OutOfOrder();
    error WrongMilestoneStatus();
    error NothingToRefund();
    error PaymentFailed();
    error RefundFailed();
    error NotResolver();
    error ReviewPeriodActive();
    error ReviewPeriodExpired();
    error AwardTooLarge();

    event Funded(address indexed client, uint256 totalAmount);
    event WorkSubmitted(uint256 indexed milestoneId, bytes32 indexed workHash);
    event PaymentReleased(uint256 indexed milestoneId, address indexed contractor, uint256 amount);
    event RemainingRefunded(address indexed client, uint256 amount);
    event WorkDisputed(uint256 indexed milestoneId, address indexed client);
    event DisputeSettled(
        uint256 indexed milestoneId, uint256 contractorAward, uint256 clientRefund
    );
    event WithdrawalCredited(address indexed account, uint256 amount);
    event Withdrawn(address indexed account, uint256 amount);

    /// @param _client Address authorized to fund and manage the escrow.
    /// @param _contractor Address that receives milestone payments.
    /// @param milestoneAmounts Fixed ETH amounts for each milestone, in wei.
    /// @notice Creates an escrow with immutable parties and milestone configuration.
    constructor(
        address _client,
        address payable _contractor,
        address _resolver,
        uint64 _reviewPeriod,
        uint128[] memory milestoneAmounts
    ) {
        if (_client == address(0) || _contractor == address(0)) {
            revert ZeroAddress();
        }
        if (_resolver == address(0)) revert ZeroAddress();
        if (_client == _contractor) revert SameParty();
        if (milestoneAmounts.length == 0) revert EmptyMilestones();
        if (milestoneAmounts.length > MAX_MILESTONES) revert TooManyMilestones();

        uint256 total = 0;
        bool invalidMilestoneAmount = false;
        for (uint256 i; i < milestoneAmounts.length; ++i) {
            uint128 milestoneAmount = milestoneAmounts[i];
            if (milestoneAmount == 0) {
                invalidMilestoneAmount = true;
            } else {
                total += milestoneAmount;
                milestones[i] = Milestone({
                    amount: milestoneAmount,
                    status: MilestoneStatus.Pending,
                    workHash: bytes32(0),
                    submittedAt: 0,
                    contractorAward: 0
                });
            }
        }
        if (invalidMilestoneAmount) revert InvalidMilestoneAmount();

        client = _client;
        contractor = _contractor;
        resolver = _resolver;
        reviewPeriod = _reviewPeriod;
        totalAmount = total;
        milestoneCount = milestoneAmounts.length;
    }

    /// @notice The client locks the exact combined value of every milestone.
    function fund() external payable {
        if (msg.sender != client) revert NotClient();
        if (funded) revert AlreadyFunded();
        if (msg.value != totalAmount) revert IncorrectPayment();

        funded = true;
        emit Funded(msg.sender, msg.value);
    }

    /// @notice The contractor submits the current milestone; milestones must be completed in order.
    function submitWork(uint256 milestoneId, bytes32 workHash) external {
        if (msg.sender != contractor) revert NotContractor();
        if (!funded) revert NotFunded();
        if (milestoneId >= milestoneCount) revert InvalidMilestoneId();
        if (milestoneId != nextMilestoneId) revert OutOfOrder();

        Milestone storage current = milestones[milestoneId];
        if (current.status != MilestoneStatus.Pending) revert WrongMilestoneStatus();

        current.workHash = workHash;
        current.submittedAt = uint64(block.timestamp);
        current.status = MilestoneStatus.Submitted;
        emit WorkSubmitted(milestoneId, workHash);
    }

    /// @notice Client disputes submitted work before its review deadline.
    function disputeWork(uint256 milestoneId) external {
        if (msg.sender != client) revert NotClient();
        if (!funded) revert NotFunded();
        if (milestoneId >= milestoneCount) revert InvalidMilestoneId();
        if (milestoneId != nextMilestoneId) revert OutOfOrder();

        Milestone storage current = milestones[milestoneId];
        if (current.status != MilestoneStatus.Submitted) revert WrongMilestoneStatus();
        if (block.timestamp >= uint256(current.submittedAt) + reviewPeriod) {
            revert ReviewPeriodExpired();
        }
        current.status = MilestoneStatus.Disputed;
        emit WorkDisputed(milestoneId, msg.sender);
    }

    /// @notice Anyone may finalize undisputed work once its review period expires.
    function finalizeWork(uint256 milestoneId) external nonReentrant {
        if (!funded) revert NotFunded();
        if (milestoneId >= milestoneCount) revert InvalidMilestoneId();
        if (milestoneId != nextMilestoneId) revert OutOfOrder();

        Milestone storage current = milestones[milestoneId];
        if (current.status != MilestoneStatus.Submitted) revert WrongMilestoneStatus();
        if (block.timestamp < uint256(current.submittedAt) + reviewPeriod) {
            revert ReviewPeriodActive();
        }
        _release(milestoneId, current, current.amount);
    }

    /// @notice Resolver settles a dispute, awarding at most the milestone amount to the contractor.
    function settleDispute(uint256 milestoneId, uint128 contractorAward) external nonReentrant {
        if (msg.sender != resolver) revert NotResolver();
        if (!funded) revert NotFunded();
        if (milestoneId >= milestoneCount) revert InvalidMilestoneId();
        if (milestoneId != nextMilestoneId) revert OutOfOrder();

        Milestone storage current = milestones[milestoneId];
        if (current.status != MilestoneStatus.Disputed) revert WrongMilestoneStatus();
        if (contractorAward > current.amount) revert AwardTooLarge();

        uint256 refundAmount = uint256(current.amount) - contractorAward;
        current.status = MilestoneStatus.Settled;
        current.contractorAward = contractorAward;
        releasedAmount += contractorAward;
        refundedAmount += refundAmount;
        nextMilestoneId = milestoneId + 1;
        emit DisputeSettled(milestoneId, contractorAward, refundAmount);

        _credit(contractor, contractorAward);
        _credit(client, refundAmount);
    }

    /// @notice The client approves the current milestone and releases its fixed tranche.
    function approveWork(uint256 milestoneId) external nonReentrant {
        if (msg.sender != client) revert NotClient();
        if (!funded) revert NotFunded();
        if (milestoneId >= milestoneCount) revert InvalidMilestoneId();
        if (milestoneId != nextMilestoneId) revert OutOfOrder();

        Milestone storage current = milestones[milestoneId];
        if (current.status != MilestoneStatus.Submitted) revert WrongMilestoneStatus();

        _release(milestoneId, current, current.amount);
    }

    function _release(uint256 milestoneId, Milestone storage current, uint256 amount) private {
        current.status = MilestoneStatus.Released;
        releasedAmount += amount;
        nextMilestoneId = milestoneId + 1;
        emit PaymentReleased(milestoneId, contractor, amount);

        _credit(contractor, amount);
    }

    /// @notice Withdraw the caller's accumulated credits to their own address.
    function withdraw() external nonReentrant {
        uint256 amount = pendingWithdrawals[msg.sender];
        if (amount == 0) revert NothingToRefund();
        pendingWithdrawals[msg.sender] = 0;
        (bool success,) = payable(msg.sender).call{value: amount}("");
        if (!success) revert PaymentFailed();
        emit Withdrawn(msg.sender, amount);
    }

    function _credit(address account, uint256 amount) private {
        if (amount == 0) return;
        pendingWithdrawals[account] += amount;
        emit WithdrawalCredited(account, amount);
    }

    /// @notice Refunds unreleased milestone tranches while no work is awaiting approval.
    /// @dev Can be called after earlier milestones were released; it never refunds submitted work.
    function cancelRemaining() external nonReentrant {
        if (msg.sender != client) revert NotClient();
        if (!funded) revert NotFunded();
        if (cancelled) revert NothingToRefund();

        uint256 firstUnreleased = nextMilestoneId;
        if (firstUnreleased >= milestoneCount) revert NothingToRefund();
        if (milestones[firstUnreleased].status != MilestoneStatus.Pending) {
            revert WrongMilestoneStatus();
        }

        bool invalidMilestoneStatus = false;
        for (uint256 i = firstUnreleased; i < milestoneCount; ++i) {
            Milestone storage milestone_ = milestones[i];
            if (milestone_.status != MilestoneStatus.Pending) {
                invalidMilestoneStatus = true;
            }
        }
        if (invalidMilestoneStatus) revert WrongMilestoneStatus();

        uint256 refundAmount = 0;
        for (uint256 i = firstUnreleased; i < milestoneCount; ++i) {
            Milestone storage milestone_ = milestones[i];
            milestone_.status = MilestoneStatus.Refunded;
            refundAmount += milestone_.amount;
        }

        cancelled = true;
        refundedAmount += refundAmount;
        emit RemainingRefunded(client, refundAmount);
        _credit(client, refundAmount);
    }
}
