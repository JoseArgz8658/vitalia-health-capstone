// Límite en memoria; no confía en encabezados de proxy.
export function createLoginAttemptLimiter(now: () => number = Date.now, maxAttempts = 10) {
  const entries = new Map<string, { count: number; until: number }>();
  const windowMs = 15 * 60 * 1000;
  return function allow(key: string): boolean {
    const time = now();
    for (const [address, entry] of entries) if (entry.until <= time) entries.delete(address);
    let entry = entries.get(key);
    if (!entry) {
      if (entries.size >= 1000) return false;
      entry = { count: 0, until: time + windowMs };
      entries.set(key, entry);
    }
    if (entry.count >= maxAttempts) return false;
    entry.count++;
    return true;
  };
}

// Nginx/Tailscale pueden representar a distintos pacientes con una única IP.
// Mantener 10 intentos por cuenta y un segundo límite por conexión evita
// bloquear a todos al iniciar sesión desde la misma puerta de entrada.
// No se usa X-Forwarded-For, que puede ser falsificado fuera del proxy.
export function createAccountAwareAttemptLimiter(now: () => number = Date.now) {
  const perConnection = createLoginAttemptLimiter(now, 200);
  const perAccount = createLoginAttemptLimiter(now, 10);
  return function allow(address: string, email: unknown): boolean {
    const input = typeof email === 'string' ? email.trim().toLowerCase() : '';
    const normalized = input.length <= 254 &&
      /^[^\\s@]+@[^\\s@]+\\.[^\\s@]+$/.test(input)
      ? input : '<invalid>';
    return perConnection(address) && perAccount(address + ':' + normalized);
  };
}
