export type ReturnSearchRecord = {
  receipt_no: string;
  id: string;
  customer_name?: string | null;
  location_name: string;
};

export function convertPurchaseToBaseUnits(quantity: number, baseUnitsPerPack: number) {
  if (!Number.isFinite(quantity) || quantity < 0 || !Number.isFinite(baseUnitsPerPack) || baseUnitsPerPack <= 0) {
    throw new Error('Enter a valid purchase quantity and pack conversion.');
  }
  return quantity * baseUnitsPerPack;
}

export function roundMoney(value: number) {
  if (!Number.isFinite(value)) throw new Error('Money amount is invalid.');
  return Math.round((value + Number.EPSILON * Math.max(1, Math.abs(value))) * 100) / 100;
}

export function cumulativeReceiptTax(previousSubtotal: number, currentSubtotal: number, rate: number, previousTax: number) {
  if (![previousSubtotal, currentSubtotal, rate, previousTax].every(Number.isFinite) || previousSubtotal < 0 || currentSubtotal < 0 || rate < 0 || rate > 1 || previousTax < 0) {
    throw new Error('Receipt tax inputs are invalid.');
  }
  return roundMoney((previousSubtotal + currentSubtotal) * rate) - roundMoney(previousTax);
}

export function searchReturnRecords<T extends ReturnSearchRecord>(records: T[], query: string) {
  const needle = query.trim().toLocaleLowerCase();
  if (!needle) return records;
  return records.filter(row => `${row.receipt_no} ${row.id} ${row.customer_name ?? ''} ${row.location_name}`.toLocaleLowerCase().includes(needle));
}

export function validateDeliveryRouteQuote(input: {
  minutes: number;
  address: string;
  routeQuoteId: string;
  now: number;
  expiresAt: number;
  userId: string;
  quoteUserId: string;
}) {
  if (!input.routeQuoteId || !input.address.trim() || !input.userId || input.userId !== input.quoteUserId || !Number.isFinite(input.minutes) || input.minutes <= 0 || input.minutes > 20) return false;
  return input.expiresAt > input.now;
}
