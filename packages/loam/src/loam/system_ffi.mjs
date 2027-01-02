import dns from "node:dns/promises";
import fs from "node:fs";
import net from "node:net";
import os from "node:os";
import { Result$Ok, Result$Error } from "../gleam.mjs";
import { FetchError$NetworkError } from "../../gleam_fetch/gleam/fetch.mjs";
import { bitarray_request_to_fetch_request } from "../../gleam_fetch/gleam_fetch_ffi.mjs";

export function hasResponseBody(response) {
  return response.body !== null;
}

export function readStdin() {
  try {
    return Result$Ok(fs.readFileSync(0, "utf8"));
  } catch (error) {
    return Result$Error(`failed to read stdin: ${error.message}`);
  }
}

export async function sendOnce(gleamRequest, local) {
  try {
    const request = bitarray_request_to_fetch_request(gleamRequest);
    const url = new URL(request.url);
    const headers = new Headers(request.headers);
    // A shared server uses the header, not the address, to choose who gets the request.
    headers.set("host", url.host);
    const options = { headers, redirect: "manual" };
    if (local) return Result$Ok(await fetch(new Request(url, request), options));

    const host = url.hostname.replace(/^\[|\]$/g, "");
    const found = await dns.lookup(host, { all: true });
    const address = found.map(({ address }) => address).find(publicAddress());
    if (!address) throw new Error(`${url.host} is not on the public internet`);
    // Connect to the address that was checked, looking up the name again could give another.
    url.hostname = net.isIPv6(address) ? `[${address}]` : address;
    options.tls = { serverName: host };
    options.keepalive = false;
    return Result$Ok(await fetch(new Request(url, request), options));
  } catch (error) {
    return Result$Error(FetchError$NetworkError(error.toString()));
  }
}

// From the IANA special purpose address registries.
const reserved = [
  "0.0.0.0/8",
  "10.0.0.0/8",
  "100.64.0.0/10",
  "127.0.0.0/8",
  "169.254.0.0/16",
  "172.16.0.0/12",
  "192.0.0.0/24",
  "192.168.0.0/16",
  "198.18.0.0/15",
  "224.0.0.0/3",
  // Everything other than 2000::/3, including IPv4 addresses written as IPv6
  "::/3",
  "4000::/2",
  "8000::/1",
  "2001::/23",
  "2002::/16",
];

// A public address can also be this computer, or another on the same network.
function publicAddress() {
  const attached = Object.values(os.networkInterfaces()).flat();
  const blocked = { ipv4: new net.BlockList(), ipv6: new net.BlockList() };
  for (const range of [...reserved, ...attached.map(({ cidr }) => cidr)]) {
    const [address, prefix] = range.split("/");
    blocked[family(address)].addSubnet(address, Number(prefix), family(address));
  }
  return (address) =>
    !blocked[family(address)].check(address, family(address));
}

function family(address) {
  return net.isIPv6(address) ? "ipv6" : "ipv4";
}
