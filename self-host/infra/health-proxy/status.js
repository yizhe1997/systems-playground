// GET /<HEALTH_TOKEN>/<service>: 200 "service-up" or 503 "service-down". Anything else is a 404.
import fs from 'fs';

const MAX_AGE_MS = 3 * 60 * 1000;

function answer(r) {
  r.headersOut['Cache-Control'] = 'no-store';
  r.headersOut['Content-Type'] = 'text/plain';

  const token = process.env.HEALTH_TOKEN;
  const path = r.uri.match(/^\/([^/]+)\/([a-z0-9-]+)$/);
  if (!token || !path || path[1] !== token) {
    r.return(404, 'not-found\n');
    return;
  }

  const file = '/results/' + path[2];
  let up;
  try {
    up = Date.now() - fs.statSync(file).mtimeMs < MAX_AGE_MS && fs.readFileSync(file, 'utf8') === 'up\n';
  } catch (e) {
    r.return(404, 'not-found\n'); // no such service, or the checker has not run yet
    return;
  }
  r.return(up ? 200 : 503, up ? 'service-up\n' : 'service-down\n');
}

export default { answer };
