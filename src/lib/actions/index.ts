/** Importing this module registers every action exactly once. */
import "./customers";
import "./services";
import "./staff";
import "./bookings";
import "./jobs";
import "./finance";
import "./expenses";
import "./reports";
import "./admin";
import "./lookup";
import "./edits";
import "./bulk";
import "./demo";
export { allActions, actionsFor, runAction, toolSchemas, getAction, resolveAction, toToolName } from "../registry";
