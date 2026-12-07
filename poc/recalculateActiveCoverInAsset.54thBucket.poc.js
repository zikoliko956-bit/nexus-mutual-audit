'use strict';

const { ethers, nexus } = require('hardhat');
const { expect } = require('chai');
const { loadFixture, time } = require('@nomicfoundation/hardhat-network-helpers');

const setup = require('../setup');
const { PoolAsset } = nexus.constants;

const DAY = 24n * 60n * 60n;
const COVER_BUCKET_SIZE = 7n * DAY;
const STAKING_BUCKET_SIZE = 28n * DAY;
const MAX_COVER_PERIOD = 365n * DAY;

const buyCoverParams = {
  coverId: 0,
  owner: ethers.ZeroAddress,
  productId: 0,
  coverAsset: PoolAsset.ETH,
  amount: ethers.parseEther('10'),
  period: Number(MAX_COVER_PERIOD),
  maxPremiumInAsset: ethers.MaxUint256,
  paymentAsset: PoolAsset.ETH,
  commissionRatio: 0,
  commissionDestination: ethers.ZeroAddress,
  ipfsData: '',
};

function ceilDiv(a, b) {
  return (a + b - 1n) / b;
}

async function buyCoverExpiringIn54thCoverBucket(fixture) {
  const { cover, pool } = fixture.contracts;
  const [coverBuyer] = fixture.accounts.members;
  const now = BigInt(await time.latest());
  const currentCoverBucketStart = (now / COVER_BUCKET_SIZE) * COVER_BUCKET_SIZE;
  let startTimestamp = currentCoverBucketStart + 6n * DAY + 1n;
  if (startTimestamp <= now) startTimestamp += COVER_BUCKET_SIZE;

  await time.setNextBlockTimestamp(Number(startTimestamp));

  const currentCoverBucketId = startTimestamp / COVER_BUCKET_SIZE;
  const expiration = startTimestamp + MAX_COVER_PERIOD;
  const expirationCoverBucketId = ceilDiv(expiration, COVER_BUCKET_SIZE);
  const expirationStakingBucketId = ceilDiv(expiration, STAKING_BUCKET_SIZE);
  const stakingBucketAtExpiration = (expiration + 2n) / STAKING_BUCKET_SIZE;

  expect(expirationCoverBucketId - currentCoverBucketId).to.equal(54n);
  expect(expirationStakingBucketId).to.be.gt(stakingBucketAtExpiration);

  await cover.connect(coverBuyer).buyCover(
    { ...buyCoverParams, owner: coverBuyer.address },
    [{ poolId: 1, coverAmountInAsset: buyCoverParams.amount }],
    { value: buyCoverParams.amount },
  );

  const coverId = await cover.getCoverDataCount();
  const coverData = await cover.getCoverData(coverId);
  return { cover, pool, coverId, startTimestamp, expiration, currentCoverBucketId, expirationCoverBucketId, allocatedCoverAmount: coverData.amount };
}

describe('PoC candidate: Cover.recalculateActiveCoverInAsset 54th bucket', function () {
  it('omits a live 365-day cover and propagates the undercount into desired MCR', async function () {
    const fixture = await loadFixture(setup);
    const { cover, pool, allocatedCoverAmount } = await buyCoverExpiringIn54thCoverBucket(fixture);
    const before = await cover.totalActiveCoverInAsset(PoolAsset.ETH);
    expect(before).to.be.gte(allocatedCoverAmount);
    expect(before).to.be.gt(0n);

    await cover.recalculateActiveCoverInAsset(PoolAsset.ETH);
    expect(await cover.totalActiveCoverInAsset(PoolAsset.ETH)).to.equal(0n);
    expect(await pool.getTotalActiveCoverAmount()).to.equal(0n);

    await time.increase(3601);
    const tx = await pool.updateMCR();
    const receipt = await tx.wait();
    const mcrUpdated = receipt.logs.map(log => {
      try { return pool.interface.parseLog(log); } catch (_) { return null; }
    }).find(event => event && event.name === 'MCRUpdated');
    expect(mcrUpdated).not.to.equal(undefined);
    expect(mcrUpdated.args.desiredMCR).to.equal(0n);
  });

  it('reverts expireCover and temporarily leaves the staking allocation locked', async function () {
    const fixture = await loadFixture(setup);
    const result = await buyCoverExpiringIn54thCoverBucket(fixture);
    const { cover, coverId, expiration } = result;
    const { stakingPool1 } = fixture.contracts;
    const allocations = await cover.getPoolAllocations(coverId);
    const allocation = allocations.find(item => item.poolId === 1n);
    expect(allocation).to.not.equal(undefined);
    const allocationBefore = await stakingPool1.coverTrancheAllocations(allocation.allocationId);
    expect(allocationBefore).to.be.gt(0n);

    await cover.recalculateActiveCoverInAsset(PoolAsset.ETH);
    expect(await cover.totalActiveCoverInAsset(PoolAsset.ETH)).to.equal(0n);

    const targetTimestamp = expiration + 2n;
    expect(ceilDiv(expiration, COVER_BUCKET_SIZE)).to.be.gt(targetTimestamp / COVER_BUCKET_SIZE);
    await time.setNextBlockTimestamp(Number(targetTimestamp));
    const firstActiveBucketAtExpiry = await stakingPool1.getFirstActiveBucketId();
    const allocationAtExpiry = await stakingPool1.coverTrancheAllocations(allocation.allocationId);
    console.log('EXPIRY_STATE', {
      targetTimestamp: targetTimestamp.toString(),
      currentStakingBucket: (targetTimestamp / STAKING_BUCKET_SIZE).toString(),
      expirationStakingBucket: ceilDiv(expiration, STAKING_BUCKET_SIZE).toString(),
      firstActiveBucketAtExpiry: firstActiveBucketAtExpiry.toString(),
      allocationAtExpiry: allocationAtExpiry.toString(),
    });
    expect(allocationAtExpiry).to.be.gt(0n);
    expect(firstActiveBucketAtExpiry).to.be.lt(ceilDiv(expiration, STAKING_BUCKET_SIZE));
    await expect(cover.expireCover(coverId)).to.be.revertedWithPanic(0x11);

    const allocationAfterFailedExpiry = await stakingPool1.coverTrancheAllocations(allocation.allocationId);
    expect(allocationAfterFailedExpiry).to.equal(allocationBefore);

    // Crossing the next 7-day bucket moves the expired bucket out of the
    // future scan range; recalculation then allows normal deallocation.
    const nextCoverBucket = (expiration / COVER_BUCKET_SIZE + 1n) * COVER_BUCKET_SIZE;
    await time.setNextBlockTimestamp(Number(nextCoverBucket + 1n));
    await cover.recalculateActiveCoverInAsset(PoolAsset.ETH);
    await cover.expireCover(coverId);

    const allocationAfterRecovery = await stakingPool1.coverTrancheAllocations(allocation.allocationId);
    expect(allocationAfterRecovery).to.equal(0n);
  });
});
