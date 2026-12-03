// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20MetadataFork {
    function decimals() external view returns (uint8);
}

interface IERC20Fork {
    function balanceOf(address account) external view returns (uint256);
    function allowance(address owner, address spender) external view returns (uint256);
}

interface IPriceFeedFork {
    function decimals() external view returns (uint8);
    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80);
}

interface IMorphoVaultLiquidityView {
    function maxWithdraw(address owner) external view returns (uint256);
    function previewWithdraw(uint256 assets) external view returns (uint256);
}

interface IOpenEdenPendingView {
    function getWithdrawalUserInfo(address user) external view returns (uint256 shares);
}

interface ISnapMainnetView {
    struct AssetView {
        address priceFeed;
        uint16 discountBps;
        uint32 maxAge;
        uint256 maxExposure;
        uint256 exposure;
        uint256 maxPrice;
    }

    function owner() external view returns (address);
    function redeemer() external view returns (address);
    function sanctionsList() external view returns (address);
    function accounted(address rwa) external view returns (uint256);
    function paused() external view returns (bool);
    function vaultLiquidity() external view returns (uint256);
    function stable() external view returns (address);
    function vault() external view returns (address);
    function assets(address rwa) external view returns (AssetView memory);
    function midasVault(address rwa) external view returns (address);
    function filed(address rwa, address redemptionVault, uint256 requestId) external view returns (uint256);
    function quote(address rwa, uint256 amountIn) external view returns (uint256);
    function maxAmountIn(address rwa) external view returns (uint256);
    function morphoAdapterFactory() external view returns (address);
    function morphoMarketLiquidity() external view returns (uint256);
    function queued(address rwa) external view returns (uint256);
    function minRedeem(address rwa) external view returns (uint256);
}

contract SnapMainnetForkSmokeTest {
    event MidasForkSnapshot(
        uint256 blockNumber,
        uint256 normalizedLivePrice,
        uint256 updatedAt,
        uint256 exposure,
        uint256 maxExposure
    );
    event MidasForkControls(bool paused, uint256 vaultLiquidity, uint256 maxPrice, uint256 maxAge, uint256 discountBps);
    event MidasQuoteSnapshot(bool quoteOk, uint256 sampleAmountIn, uint256 quotedStableOut, uint256 maxAmountIn);
    event VaultLiquidityCrossCheck(uint256 snapLiquidity, uint256 vaultMaxWithdraw, uint256 previewSharesForSnapLiquidity);
    event MorphoLiquidityBreakdown(address factory, uint256 idleStable, uint256 adapterMarketLiquidity, uint256 snapReportedLiquidity);
    event MidasRedemptionState(
        address redeemer,
        address sanctionsList,
        address redemptionVault,
        uint256 snapStableBalance,
        uint256 snapRwaBalance,
        uint256 accountedRwa,
        uint256 exposure,
        uint256 filedAllowance
    );
    event OpenEdenRedemptionState(
        address redeemer,
        address sanctionsList,
        address rwa,
        uint256 stableBalance,
        uint256 rwaBalance,
        uint256 accounted,
        uint256 exposure,
        uint256 queued,
        uint256 pending,
        uint256 minRedeem
    );
    address constant SNAP_MIDAS = 0xdEEF55CD91aDb852fC6F7eb50a2411696Fd292Fe;
    address constant SNAP_OPENEDEN = 0x4e8e43608e0a07BC8335f768a02571314F76a734;
    address constant MTBILL = 0xDD629E5241CbC5919847783e6C96B2De4754e438;
    address constant TBILL = 0xdd50C053C096CB04A3e3362E2b622529EC5f2e8a;

    function _checkProxy(address target) internal view {
        require(target.code.length > 0, "proxy has no code on fork");
        ISnapMainnetView snap = ISnapMainnetView(target);
        require(snap.owner() != address(0), "proxy owner is zero");
        require(snap.stable() != address(0), "stable is zero");
        require(snap.vault() != address(0), "vault is zero");
        snap.paused();
        snap.vaultLiquidity();
    }

    function testSnapMidasMainnetProxyReadOnlySmoke() external view {
        _checkProxy(SNAP_MIDAS);
    }

    function testSnapOpenEdenMainnetProxyReadOnlySmoke() external view {
        _checkProxy(SNAP_OPENEDEN);
    }

    function testMidasMTBillFeedAndMaxPriceOnMainnetFork() external {
        ISnapMainnetView snap = ISnapMainnetView(SNAP_MIDAS);
        require(MTBILL.code.length > 0, "mTBILL token missing");
        ISnapMainnetView.AssetView memory a = snap.assets(MTBILL);
        require(a.priceFeed != address(0), "mTBILL not configured");
        require(a.maxAge > 0, "mTBILL maxAge is zero");
        require(snap.midasVault(MTBILL) != address(0), "mTBILL redemption vault unset");

        (, int256 answer,, uint256 updatedAt,) = IPriceFeedFork(a.priceFeed).latestRoundData();
        require(answer > 0, "mTBILL feed answer invalid");
        require(updatedAt <= block.timestamp, "mTBILL feed timestamp is future");
        require(block.timestamp - updatedAt <= a.maxAge, "mTBILL feed stale");

        uint256 stableScale = 10 ** IERC20MetadataFork(snap.stable()).decimals();
        uint256 feedScale = 10 ** IPriceFeedFork(a.priceFeed).decimals();
        uint256 rwaScale = 10 ** IERC20MetadataFork(MTBILL).decimals();
        uint256 value = uint256(answer) * stableScale;
        uint256 units = feedScale * rwaScale;
        uint256 normalizedPrice = (value * 1e18) / units;
        require(normalizedPrice <= a.maxPrice, "configured maxPrice below live feed price");
        require(a.discountBps < 10_000, "invalid configured discount");

        _emitOperationalSnapshot(snap, a, normalizedPrice, updatedAt);
    }
    function _emitOperationalSnapshot(
        ISnapMainnetView snap,
        ISnapMainnetView.AssetView memory a,
        uint256 normalizedPrice,
        uint256 updatedAt
    ) internal {
        uint8 rwaDecimals = IERC20MetadataFork(MTBILL).decimals();
        require(rwaDecimals <= 18, "unexpected mTBILL decimals");
        uint256 sampleAmountIn = 10 ** rwaDecimals;
        bool quoteOk;
        uint256 quotedStableOut;
        if (!snap.paused()) {
            try snap.quote(MTBILL, sampleAmountIn) returns (uint256 out) {
                quoteOk = true;
                quotedStableOut = out;
            } catch {}
        }
        emit MidasForkSnapshot(block.number, normalizedPrice, updatedAt, a.exposure, a.maxExposure);
        emit MidasForkControls(snap.paused(), snap.vaultLiquidity(), a.maxPrice, a.maxAge, a.discountBps);
        emit MidasQuoteSnapshot(quoteOk, sampleAmountIn, quotedStableOut, snap.maxAmountIn(MTBILL));
        _emitLiquiditySnapshot(snap);
        _emitRedemptionSnapshot(snap, a.exposure);
    }

    function _emitLiquiditySnapshot(ISnapMainnetView snap) internal {
        uint256 reportedLiquidity = snap.vaultLiquidity();
        uint256 vaultMaxWithdraw = IMorphoVaultLiquidityView(snap.vault()).maxWithdraw(address(snap));
        uint256 previewShares = IMorphoVaultLiquidityView(snap.vault()).previewWithdraw(reportedLiquidity);
        emit VaultLiquidityCrossCheck(reportedLiquidity, vaultMaxWithdraw, previewShares);
        uint256 idleStable = IERC20Fork(snap.stable()).balanceOf(snap.vault());
        uint256 adapterLiquidity = snap.morphoMarketLiquidity();
        emit MorphoLiquidityBreakdown(snap.morphoAdapterFactory(), idleStable, adapterLiquidity, reportedLiquidity);
    }

    function testOpenEdenTBILLRedemptionSnapshotOnMainnetFork() external {
        ISnapMainnetView snap = ISnapMainnetView(SNAP_OPENEDEN);
        require(TBILL.code.length > 0, "OpenEden TBILL token missing");
        ISnapMainnetView.AssetView memory a = snap.assets(TBILL);
        require(a.priceFeed != address(0), "TBILL not configured on SnapOpenEden");
        (, int256 answer,, uint256 updatedAt,) = IPriceFeedFork(a.priceFeed).latestRoundData();
        require(answer > 0, "TBILL feed answer invalid");
        require(updatedAt <= block.timestamp, "TBILL feed timestamp is future");
        require(block.timestamp - updatedAt <= a.maxAge, "TBILL feed stale");
        _emitOpenEdenRedemptionSnapshot(snap, a.exposure);
    }

    function _emitOpenEdenRedemptionSnapshot(ISnapMainnetView snap, uint256 exposure) internal {
        uint256 stableBalance = IERC20Fork(snap.stable()).balanceOf(address(snap));
        uint256 rwaBalance = IERC20Fork(TBILL).balanceOf(address(snap));
        uint256 accounted = snap.accounted(TBILL);
        uint256 queuedAmount = snap.queued(TBILL);
        uint256 pending = IOpenEdenPendingView(TBILL).getWithdrawalUserInfo(address(snap));
        emit OpenEdenRedemptionState(
            snap.redeemer(),
            snap.sanctionsList(),
            TBILL,
            stableBalance,
            rwaBalance,
            accounted,
            exposure,
            queuedAmount,
            pending,
            snap.minRedeem(TBILL)
        );
    }

    function _emitRedemptionSnapshot(ISnapMainnetView snap, uint256 exposure) internal {
        address redemptionVault = snap.midasVault(MTBILL);
        uint256 stableBalance = IERC20Fork(snap.stable()).balanceOf(address(snap));
        uint256 rwaBalance = IERC20Fork(MTBILL).balanceOf(address(snap));
        uint256 allowanceToMidas = IERC20Fork(MTBILL).allowance(address(snap), redemptionVault);
        emit MidasRedemptionState(
            snap.redeemer(),
            snap.sanctionsList(),
            redemptionVault,
            stableBalance,
            rwaBalance,
            snap.accounted(MTBILL),
            exposure,
            allowanceToMidas
        );
    }
}
