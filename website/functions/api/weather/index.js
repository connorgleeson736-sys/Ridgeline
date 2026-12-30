// Cloudflare Pages: the forecast for a point and height (worker/weather.js).
import { weather } from '../../../worker/weather.js';

export const onRequestGet = (context) => weather(new URL(context.request.url).searchParams, context);
