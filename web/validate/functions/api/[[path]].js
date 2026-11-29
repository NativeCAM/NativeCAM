// Mounts the validate site's API at /api/*. See functions/_lib/api.js.
// SPDX-License-Identifier: GPL-3.0-or-later
import { handle } from "../_lib/api.js";

export const onRequest = ({ request, env }) => handle(request, env);
