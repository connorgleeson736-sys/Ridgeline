// Cloudflare Pages: the NZ Avalanche Advisory's regions and forecasts (worker/avalanche.js).
import { avalanche } from '../../../worker/avalanche.js';

export const onRequestGet = ({ params }) => avalanche(params.what);
