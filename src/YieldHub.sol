// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {IYieldHub} from "./interfaces/IYieldHub.sol";
import {IYieldSourceAdapter} from "./interfaces/IYieldSourceAdapter.sol";

/// @notice Routing and custody layer for stable and WETH yield sources.
contract YieldHub is AccessControl, IYieldHub {
    using SafeERC20 for IERC20;

    bytes32 public constant SOURCE_MANAGER_ROLE = keccak256("SOURCE_MANAGER_ROLE");
    bytes32 public constant PAUSER_ROLE = keccak256("PAUSER_ROLE");

    uint256 public constant BPS = 10_000;
    uint256 public immutable minActivationDelay;

    struct SourceConfig {
        address adapter;
        bool exists;
        bool enabled;
        uint64 activateAfter;
        uint256 maxMigrationAmount;
    }

    mapping(address asset => mapping(bytes32 sourceId => SourceConfig cfg)) public sources;
    mapping(address asset => bytes32 sourceId) public activeSourceId;
    mapping(address asset => bool paused) private _assetPaused;
    mapping(address asset => address controller) public override assetController;
    mapping(address asset => uint256 toleranceBps) public migrationToleranceBps;

    error UnauthorizedController();
    error AssetPaused();
    error SourceNotFound();
    error SourceNotEnabled();
    error NotReady();
    error WrongAsset();
    error InvalidParams();
    error MigrationTooLarge();
    error ExcessiveMigrationLoss();

    event ControllerSet(address indexed asset, address indexed controller);
    event AssetPausedSet(address indexed asset, bool paused);
    event SourceAdded(address indexed asset, bytes32 indexed sourceId, address adapter, uint256 maxMigrationAmount);
    event SourceActivationQueued(address indexed asset, bytes32 indexed sourceId, uint64 activateAfter);
    event SourceActivated(address indexed asset, bytes32 indexed sourceId, address adapter);
    event MigrationToleranceSet(address indexed asset, uint256 toleranceBps);
    event SourceMaxMigrationSet(address indexed asset, bytes32 indexed sourceId, uint256 maxMigrationAmount);
    event MigrationStarted(address indexed asset, bytes32 indexed fromId, bytes32 indexed toId, uint256 amount);
    event MigrationCompleted(address indexed asset, bytes32 indexed fromId, bytes32 indexed toId, uint256 amountIn, uint256 amountOut);
    event MigrationResidual(address indexed asset, bytes32 indexed sourceId, uint256 residualAmount);

    constructor(address admin, uint256 minActivationDelay_) {
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        _grantRole(SOURCE_MANAGER_ROLE, admin);
        _grantRole(PAUSER_ROLE, admin);
        minActivationDelay = minActivationDelay_;
    }

    modifier onlyController(address asset) {
        if (msg.sender != assetController[asset]) revert UnauthorizedController();
        _;
    }

    /**
     * @notice Sets the authorized controller for a specific asset.
     * @dev Only the configured controller for an asset can call `deposit/withdraw` for that asset.
     * @param asset ERC20 asset managed through this hub.
     * @param controller Controller contract address (e.g. LongETH for stables, ETHEngine for WETH).
     */
    function setAssetController(address asset, address controller) external onlyRole(DEFAULT_ADMIN_ROLE) {
        assetController[asset] = controller;
        emit ControllerSet(asset, controller);
    }

    /**
     * @notice Pauses or unpauses routing operations for a specific asset.
     * @param asset ERC20 asset whose routing should be paused/unpaused.
     * @param paused New pause flag value.
     */
    function setAssetPaused(address asset, bool paused) external onlyRole(PAUSER_ROLE) {
        _assetPaused[asset] = paused;
        emit AssetPausedSet(asset, paused);
    }

    /**
     * @notice Returns whether an asset is currently paused.
     * @param asset ERC20 asset queried.
     * @return True when paused, false otherwise.
     */
    function isAssetPaused(address asset) external view override returns (bool) {
        return _assetPaused[asset];
    }

    /**
     * @notice Sets allowed migration loss tolerance for an asset (in bps).
     * @dev Migration reverts if `post + tolerance < pre`.
     * @param asset ERC20 asset whose migration tolerance is being updated.
     * @param toleranceBps_ Maximum tolerated relative loss in basis points.
     */
    function setMigrationToleranceBps(address asset, uint256 toleranceBps_) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (toleranceBps_ > BPS) revert InvalidParams();
        migrationToleranceBps[asset] = toleranceBps_;
        emit MigrationToleranceSet(asset, toleranceBps_);
    }

    /**
     * @notice Registers a source adapter for an asset.
     * @dev Adapter asset must match the configured `asset`; otherwise call reverts.
     * @param asset ERC20 asset managed by the source.
     * @param sourceId Source identifier used for activation/migration.
     * @param adapter Adapter contract implementing `IYieldSourceAdapter`.
     * @param maxMigrationAmount Maximum allowed migration amount per `migrateAsset` call.
     */
    function addSource(address asset, bytes32 sourceId, address adapter, uint256 maxMigrationAmount)
        external
        onlyRole(SOURCE_MANAGER_ROLE)
    {
        if (adapter == address(0) || sourceId == bytes32(0)) revert InvalidParams();
        if (IYieldSourceAdapter(adapter).asset() != asset) revert WrongAsset();
        SourceConfig storage cfg = sources[asset][sourceId];
        cfg.adapter = adapter;
        cfg.exists = true;
        cfg.maxMigrationAmount = maxMigrationAmount;

        emit SourceAdded(asset, sourceId, adapter, maxMigrationAmount);
    }

    /**
     * @notice Updates per-call migration cap for a source.
     * @param asset ERC20 asset managed by the source.
     * @param sourceId Source identifier.
     * @param maxMigrationAmount Maximum migration amount allowed per call.
     */
    function setSourceMaxMigrationAmount(address asset, bytes32 sourceId, uint256 maxMigrationAmount)
        external
        onlyRole(SOURCE_MANAGER_ROLE)
    {
        SourceConfig storage cfg = sources[asset][sourceId];
        if (!cfg.exists) revert SourceNotFound();
        cfg.maxMigrationAmount = maxMigrationAmount;
        emit SourceMaxMigrationSet(asset, sourceId, maxMigrationAmount);
    }

    /**
     * @notice Queues source activation after a timelock delay.
     * @dev Activation requires a separate `activateSource` call once ETA is reached.
     * @param asset ERC20 asset whose source is being queued.
     * @param sourceId Source identifier to queue.
     * @param activateAfter Earliest timestamp when activation is allowed.
     */
    function queueActivation(address asset, bytes32 sourceId, uint64 activateAfter) external onlyRole(SOURCE_MANAGER_ROLE) {
        SourceConfig storage cfg = sources[asset][sourceId];
        if (!cfg.exists) revert SourceNotFound();

        uint64 minEta = uint64(block.timestamp + minActivationDelay);
        if (activateAfter < minEta) revert NotReady();

        cfg.enabled = true;
        cfg.activateAfter = activateAfter;
        emit SourceActivationQueued(asset, sourceId, activateAfter);
    }

    /**
     * @notice Activates a queued source for an asset.
     * @param asset ERC20 asset whose source is being activated.
     * @param sourceId Source identifier to activate.
     */
    function activateSource(address asset, bytes32 sourceId) external onlyRole(SOURCE_MANAGER_ROLE) {
        SourceConfig storage cfg = sources[asset][sourceId];
        if (!cfg.exists) revert SourceNotFound();
        if (!cfg.enabled) revert SourceNotEnabled();
        if (block.timestamp < cfg.activateAfter) revert NotReady();

        activeSourceId[asset] = sourceId;
        emit SourceActivated(asset, sourceId, cfg.adapter);
    }

    /**
     * @notice Returns active source id and adapter for an asset.
     * @param asset ERC20 asset queried.
     * @return sourceId Active source id (or zero when none active).
     * @return adapter Active source adapter address (or zero when none active).
     */
    function activeSource(address asset) public view override returns (bytes32 sourceId, address adapter) {
        sourceId = activeSourceId[asset];
        if (sourceId == bytes32(0)) return (bytes32(0), address(0));
        adapter = sources[asset][sourceId].adapter;
    }

    /**
     * @notice Deposits an asset into its active source.
     * @dev Callable only by the asset's configured controller.
     * @param asset ERC20 asset to deposit.
     * @param amount Asset amount to route.
     * @return credited Amount reported as deposited by the adapter.
     */
    function deposit(address asset, uint256 amount) external override onlyController(asset) returns (uint256 credited) {
        if (_assetPaused[asset]) revert AssetPaused();
        (, address adapter) = activeSource(asset);
        if (adapter == address(0)) revert SourceNotFound();

        IERC20(asset).safeTransferFrom(msg.sender, address(this), amount);
        IERC20(asset).forceApprove(adapter, amount);
        credited = IYieldSourceAdapter(adapter).deposit(amount);
    }

    /**
     * @notice Withdraws an asset from its active source.
     * @dev Callable only by the asset's configured controller.
     * @param asset ERC20 asset to withdraw.
     * @param amount Target amount to withdraw.
     * @param to Receiver for withdrawn assets.
     * @return debited Actual amount withdrawn by adapter.
     */
    function withdraw(address asset, uint256 amount, address to)
        external
        override
        onlyController(asset)
        returns (uint256 debited)
    {
        if (_assetPaused[asset]) revert AssetPaused();
        (, address adapter) = activeSource(asset);
        if (adapter == address(0)) revert SourceNotFound();
        debited = IYieldSourceAdapter(adapter).withdraw(amount, to);
    }

    /**
     * @notice Returns aggregate managed balance for an asset (idle + active source).
     * @param asset ERC20 asset queried.
     * @return Total managed assets tracked by hub for this asset.
     */
    function totalManagedAssets(address asset) public view override returns (uint256) {
        uint256 idle = IERC20(asset).balanceOf(address(this));
        (, address adapter) = activeSource(asset);
        if (adapter == address(0)) return idle;
        return idle + IYieldSourceAdapter(adapter).totalAssets();
    }

    /**
     * @notice Previews expected migration output for a source transition.
     * @dev This is a conservative helper for runbooks and pre-flight checks.
     * @param asset ERC20 asset to migrate.
     * @param fromId Source id migrating out.
     * @param toId Source id migrating in.
     * @param amount Requested migration amount.
     * @return expectedOut Expected amount that can be migrated.
     */
    function previewMigrate(address asset, bytes32 fromId, bytes32 toId, uint256 amount)
        external
        view
        override
        returns (uint256 expectedOut)
    {
        SourceConfig storage fromCfg = sources[asset][fromId];
        SourceConfig storage toCfg = sources[asset][toId];
        if (!fromCfg.exists || !toCfg.exists) revert SourceNotFound();
        uint256 totalFrom = IYieldSourceAdapter(fromCfg.adapter).totalAssets();
        expectedOut = amount > totalFrom ? totalFrom : amount;
    }

    /**
     * @notice Migrates asset liquidity from one source to another.
     * @dev Asset must be paused before migration to keep state transitions deterministic.
     * @param asset ERC20 asset to migrate.
     * @param fromId Source id migrating out.
     * @param toId Source id migrating in.
     * @param amount Requested migration amount.
     * @return amountOut Actual amount deposited into destination source.
     */
    function migrateAsset(address asset, bytes32 fromId, bytes32 toId, uint256 amount)
        external
        onlyRole(SOURCE_MANAGER_ROLE)
        returns (uint256 amountOut)
    {
        if (!_assetPaused[asset]) revert AssetPaused();

        SourceConfig storage fromCfg = sources[asset][fromId];
        SourceConfig storage toCfg = sources[asset][toId];
        if (!fromCfg.exists || !toCfg.exists) revert SourceNotFound();
        if (fromCfg.maxMigrationAmount != 0 && amount > fromCfg.maxMigrationAmount) revert MigrationTooLarge();

        uint256 pre =
            IERC20(asset).balanceOf(address(this)) + IYieldSourceAdapter(fromCfg.adapter).totalAssets()
                + IYieldSourceAdapter(toCfg.adapter).totalAssets();
        emit MigrationStarted(asset, fromId, toId, amount);

        uint256 amountIn = IYieldSourceAdapter(fromCfg.adapter).withdraw(amount, address(this));
        IERC20(asset).forceApprove(toCfg.adapter, amountIn);
        amountOut = IYieldSourceAdapter(toCfg.adapter).deposit(amountIn);

        uint256 post =
            IERC20(asset).balanceOf(address(this)) + IYieldSourceAdapter(fromCfg.adapter).totalAssets()
                + IYieldSourceAdapter(toCfg.adapter).totalAssets();
        uint256 tolerance = (pre * migrationToleranceBps[asset]) / BPS;
        if (post + tolerance < pre) revert ExcessiveMigrationLoss();

        uint256 residual = IERC20(asset).balanceOf(address(this));
        if (residual > 0) emit MigrationResidual(asset, fromId, residual);
        emit MigrationCompleted(asset, fromId, toId, amountIn, amountOut);
    }
}
