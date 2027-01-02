import util from "node:util";
import { toList } from "../../gleam.mjs";

export const parseEnv = contents => toList(Object.entries(util.parseEnv(contents)));
