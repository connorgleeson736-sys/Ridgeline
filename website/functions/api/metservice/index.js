// Cloudflare Pages: MetService's current watches and warnings (worker/metservice.js).
import { metservice } from '../../../worker/metservice.js';

export const onRequestGet = (context) => metservice(context);
