import { serve } from 'https://deno.land/std@0.224.0/http/server.ts';

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

const origins: Record<string, string> = {
  'Provo Campus Store': '150 N University Ave, Provo, UT 84601',
  'Orem Store': '470 N State St, Orem, UT 84057',
};
const headers = (extra: Record<string, string> = {}) => ({ ...cors, ...extra });
const jsonError = (error: string, status: number) => Response.json({ error }, { status, headers: cors });

serve(async (request) => {
  if (request.method === 'OPTIONS') return new Response('ok', { headers: cors });
  if (request.method !== 'POST') return jsonError('Use POST.', 405);

  const apiKey = Deno.env.get('GOOGLE_ROUTES_API_KEY');
  if (!apiKey) return jsonError('Delivery routing is unavailable. Choose pickup or ask a manager for help.', 503);
  const supabaseUrl = Deno.env.get('SUPABASE_URL');
  const anonKey = Deno.env.get('SUPABASE_ANON_KEY');
  const serviceKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  const authorization = request.headers.get('Authorization');
  if (!supabaseUrl || !anonKey || !serviceKey) return jsonError('Delivery verification is unavailable. Choose pickup and try again later.', 503);
  if (!authorization?.startsWith('Bearer ')) return jsonError('Sign in again before checking delivery.', 401);

  try {
    const authResponse = await fetch(`${supabaseUrl}/auth/v1/user`, {
      headers: { apikey: anonKey, Authorization: authorization },
    });
    if (!authResponse.ok) return jsonError('Your sign-in could not be verified. Sign in again to check delivery.', 401);
    const user = await authResponse.json() as { id?: string };
    if (!user.id) return jsonError('Your sign-in could not be verified. Sign in again to check delivery.', 401);
    const profileResponse = await fetch(`${supabaseUrl}/rest/v1/profiles?select=role&user_id=eq.${encodeURIComponent(user.id)}`, {
      headers: { apikey: serviceKey, Authorization: `Bearer ${serviceKey}` },
    });
    if (!profileResponse.ok) return jsonError('Customer access could not be verified. Choose pickup or contact support.', 403);
    const profiles = await profileResponse.json() as { role?: string }[];
    if (profiles[0]?.role !== 'Customer') return jsonError('Customer access could not be verified. Choose pickup or contact support.', 403);

    const body = await request.json() as { location?: unknown; address?: unknown };
    const origin = typeof body.location === 'string' ? origins[body.location] : undefined;
    const address = typeof body.address === 'string' ? body.address.trim() : '';
    if (!origin || address.length < 8 || address.length > 240) {
      return jsonError('Choose a store and enter a complete delivery address.', 400);
    }

    const routeResponse = await fetch('https://routes.googleapis.com/directions/v2:computeRoutes', {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'X-Goog-Api-Key': apiKey,
        'X-Goog-FieldMask': 'routes.duration,routes.distanceMeters',
      },
      body: JSON.stringify({
        origin: { address: origin },
        destination: { address },
        travelMode: 'DRIVE',
        routingPreference: 'TRAFFIC_AWARE',
        departureTime: new Date(Date.now() + 5 * 60_000).toISOString(),
        languageCode: 'en-US',
        units: 'IMPERIAL',
      }),
    });
    if (!routeResponse.ok) return jsonError('We could not calculate a driving route for that address. Check it or choose pickup.', 502);
    const data = await routeResponse.json() as { routes?: { duration?: string; distanceMeters?: number }[] };
    const route = data.routes?.[0];
    const seconds = Number(route?.duration?.replace(/s$/, ''));
    const distanceMeters = Number(route?.distanceMeters);
    if (!Number.isFinite(seconds) || seconds <= 0 || !Number.isFinite(distanceMeters) || distanceMeters <= 0) {
      return jsonError('No driving route was found for that address. Check it or choose pickup.', 422);
    }
    const oneWayMinutes = Math.ceil(seconds / 60);
    if (oneWayMinutes > 20) {
      return jsonError('Sorry, this address is outside our delivery range. We deliver within a 20-minute drive of this store. Please choose pickup or try another location.', 422);
    }

    const now = new Date();
    const quoteResponse = await fetch(`${supabaseUrl}/rest/v1/erp_delivery_route_quotes`, {
      method: 'POST',
      headers: {
        apikey: serviceKey,
        Authorization: `Bearer ${serviceKey}`,
        'Content-Type': 'application/json',
        Prefer: 'return=representation',
      },
      body: JSON.stringify({
        user_id: user.id,
        location_name: body.location,
        delivery_address: address,
        one_way_minutes: oneWayMinutes,
        distance_miles: distanceMeters / 1609.344,
        expires_at: new Date(now.getTime() + 5 * 60_000).toISOString(),
      }),
    });
    if (!quoteResponse.ok) return jsonError('We could not save a verified delivery estimate. Choose pickup or retry.', 503);
    const quoteRows = await quoteResponse.json() as { id?: string }[];
    const routeQuoteId = quoteRows[0]?.id;
    if (!routeQuoteId) return jsonError('We could not verify the route. Choose pickup or retry.', 503);

    return Response.json({ routeQuoteId, oneWayMinutes, distanceMiles: distanceMeters / 1609.344 }, { headers: cors });
  } catch {
    return jsonError('We could not verify a driving route. Check the address or choose pickup.', 503);
  }
});
