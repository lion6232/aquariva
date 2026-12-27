import { REFERENCE_LEVELS } from "./reference-levels-flat.ts";

export type Tube = string[];
export type Move = { from: number; to: number };
export const CAPACITY = 4;

function randomForLevel(level: number): () => number {
  let seed = (Math.max(1, Math.floor(level)) * 2654435761) >>> 0;
  return () => { seed = (seed * 1664525 + 1013904223) >>> 0; return seed / 4294967296; };
}
function topRun(tube: Tube): number {
  if (!tube.length) return 0;
  const top = tube[tube.length - 1];
  let count = 0;
  for (let i = tube.length - 1; i >= 0 && tube[i] === top; i--) count++;
  return count;
}
export function canPour(from: Tube, to: Tube, capacity = CAPACITY): boolean {
  return from.length > 0 && to.length < capacity &&
    (to.length === 0 || to[to.length - 1] === from[from.length - 1]);
}
export function pour(tubes: Tube[], from: number, to: number, capacity = CAPACITY): Tube[] | null {
  if (from === to || !tubes[from] || !tubes[to] || !canPour(tubes[from], tubes[to], capacity)) return null;
  const next = tubes.map(tube => [...tube]);
  const amount = Math.min(topRun(next[from]), capacity - next[to].length);
  for (let i = 0; i < amount; i++) next[to].push(next[from].pop()!);
  return next;
}
export function isSolved(tubes: Tube[], capacity = CAPACITY): boolean {
  return tubes.every(tube => tube.length === 0 ||
    (tube.length === capacity && tube.every(color => color === tube[0])));
}
export type GeneratedLevel = { tubes: Tube[]; solution: Move[] };

export function getLevelCapacity(level: number): number {
  const safeLevel = Math.max(1, Math.floor(level));
  const referenceCapacity = REFERENCE_LEVELS[safeLevel - 1]?.[0];
  if (referenceCapacity) return referenceCapacity;
  return Math.floor((safeLevel - 2597) / 3) % 4 === 3 ? 8 : 6;
}

function decodeReferenceMoveSequence(encoded: string): Move[] {
  const moves: Move[] = [];
  for (let i = 0; i + 1 < encoded.length; i += 2) {
    moves.push({ from: Number.parseInt(encoded[i], 36), to: Number.parseInt(encoded[i + 1], 36) });
  }
  return moves;
}

export function createLevelWithSolution(level: number): GeneratedLevel {
  const safeLevel = Math.max(1, Math.floor(level));
  const reference = REFERENCE_LEVELS[safeLevel - 1];
  if (reference) {
    const [capacity, encodedTubes, encodedSteps] = reference;
    const tubeRecords = typeof encodedTubes === "string" ? encodedTubes.split(".") : encodedTubes;
    const tubes = tubeRecords.map(encoded => [...encoded].filter(color => color !== "0").reverse());
    const solution = decodeReferenceMoveSequence(encodedSteps);
    const solved = replaySolution(tubes, solution, capacity);
    if (tubes.some(tube => tube.length > capacity) || !solved || !isSolved(solved, capacity)) {
      throw new Error("Embedded reference level failed validation: " + safeLevel);
    }
    return { tubes, solution };
  }

  const capacity = getLevelCapacity(safeLevel);
  const colorCount = Math.min(4 + Math.floor(Math.max(0, safeLevel - 2597) / 24), 12);
  const tubes: Tube[] = Array.from({ length: colorCount }, (_, index) => Array(capacity).fill((index + 1).toString(36)));
  tubes.push([], []);
  const random = randomForLevel(safeLevel);
  const reverseMoves: Move[] = [];
  const targetSteps = Math.min(30 + Math.floor(Math.max(0, safeLevel - 2597) / 6), 180);
  for (let step = 0; step < targetSteps; step++) {
    const candidates: Array<{ source: number; destination: number; amount: number }> = [];
    for (let destination = 0; destination < tubes.length; destination++) {
      const dest = tubes[destination];
      if (!dest.length) continue;
      const color = dest[dest.length - 1];
      const run = topRun(dest);
      for (let source = 0; source < tubes.length; source++) {
        if (source === destination) continue;
        const src = tubes[source];
        if (src.length >= capacity || (src.length > 0 && src[src.length - 1] === color)) continue;
        const previous = reverseMoves[reverseMoves.length - 1];
        if (previous && previous.from === destination && previous.to === source) continue;
        const reversibleRun = run === dest.length ? run : run - 1;
        const maxAmount = Math.min(reversibleRun, capacity - src.length);
        for (let amount = 1; amount <= maxAmount; amount++) candidates.push({ source, destination, amount });
      }
    }
    if (!candidates.length) break;
    const choice = candidates[Math.floor(random() * candidates.length)];
    for (let unit = 0; unit < choice.amount; unit++) tubes[choice.source].push(tubes[choice.destination].pop()!);
    reverseMoves.push({ from: choice.source, to: choice.destination });
  }
  const solution = reverseMoves.reverse();
  let check = tubes.map(tube => [...tube]);
  for (const move of solution) {
    const next = pour(check, move.from, move.to, capacity);
    if (!next) throw new Error("Procedural server solution contains an illegal move at level " + safeLevel);
    check = next;
  }
  if (!isSolved(check, capacity)) throw new Error("Procedural server level failed solvability check: " + safeLevel);
  return { tubes: tubes.map(tube => [...tube]), solution };
}

function replaySolution(start: Tube[], solution: Move[], capacity: number): Tube[] | null {
  let state = start.map(tube => [...tube]);
  for (const move of solution) {
    const next = pour(state, move.from, move.to, capacity);
    if (!next) return null;
    state = next;
  }
  return state;
}

export function createLevel(level: number): Tube[] {
  return createLevelWithSolution(level).tubes;
}
export function verifyCompletion(level: number, moves: unknown, extraTube = false): { valid: boolean; moveCount: number } {
  if (!Number.isInteger(level) || level < 1 || level > 10000 || !Array.isArray(moves) || moves.length > 1000) {
    return { valid: false, moveCount: 0 };
  }
  const capacity = getLevelCapacity(level);
  let state = createLevel(level);
  if (extraTube) state.push([]);
  for (const raw of moves) {
    if (!raw || typeof raw !== "object") return { valid: false, moveCount: moves.length };
    const move = raw as Record<string, unknown>;
    if (!Number.isInteger(move.from) || !Number.isInteger(move.to)) return { valid: false, moveCount: moves.length };
    const next = pour(state, Number(move.from), Number(move.to), capacity);
    if (!next) return { valid: false, moveCount: moves.length };
    state = next;
  }
  return { valid: isSolved(state, capacity), moveCount: moves.length };
}

function boardKey(tubes: Tube[]): string {
  // Tube order is irrelevant to solvability; sorting removes symmetric states.
  return JSON.stringify(tubes.map(tube => [...tube]).sort((a, b) => JSON.stringify(a).localeCompare(JSON.stringify(b))));
}

export function getHintMove(level: number, moves: unknown, extraTube = false): Move | null {
  if (!Number.isInteger(level) || level < 1 || level > 10000 || !Array.isArray(moves) || moves.length > 1000) return null;
  const generated = createLevelWithSolution(level);
  const capacity = getLevelCapacity(level);
  let start = generated.tubes.map(tube => [...tube]);
  if (extraTube) start.push([]);
  let followsGeneratedSolution = true;
  let moveIndex = 0;
  for (const raw of moves) {
    if (!raw || typeof raw !== "object") return null;
    const move = raw as Record<string, unknown>;
    if (!Number.isInteger(move.from) || !Number.isInteger(move.to)) return null;
    const normalized = { from: Number(move.from), to: Number(move.to) };
    const expected = generated.solution[moveIndex];
    if (!expected || expected.from !== normalized.from || expected.to !== normalized.to) followsGeneratedSolution = false;
    const next = pour(start, normalized.from, normalized.to, capacity);
    if (!next) return null;
    start = next;
    moveIndex++;
  }
  if (isSolved(start, capacity)) return null;
  // Fast path: when the player follows the constructive solution, no graph
  // search is needed. The extra tube is appended, so original tube indexes stay valid.
  if (followsGeneratedSolution && moveIndex < generated.solution.length) {
    return generated.solution[moveIndex];
  }

  // Search from the player's actual board, not from the level's opening state.
  // Breadth-first search returns a move that belongs to a complete solution.
  // Canonical keys collapse states that differ only by tube ordering.
  type Node = { board: Tube[]; first: Move | null };
  const queue: Node[] = [{ board: start, first: null }];
  const visited = new Set<string>([boardKey(start)]);
  const maxVisited = 80000;

  for (let head = 0; head < queue.length && visited.size <= maxVisited; head++) {
    const node = queue[head];
    const seenSources = new Set<string>();
    for (let from = 0; from < node.board.length; from++) {
      const source = node.board[from];
      if (!source.length || (source.length === capacity && source.every(color => color === source[0]))) continue;
      const sourceKey = source.join(",");
      if (seenSources.has(sourceKey)) continue;
      seenSources.add(sourceKey);

      const seenTargets = new Set<string>();
      for (let to = 0; to < node.board.length; to++) {
        if (from === to || !canPour(source, node.board[to], capacity)) continue;
        const targetKey = node.board[to].join(",");
        if (seenTargets.has(targetKey)) continue;
        seenTargets.add(targetKey);

        // Moving a complete top run from a tube into an empty tube only
        // relocates it; avoid this symmetry unless it is needed to split it.
        const next = pour(node.board, from, to, capacity);
        if (!next) continue;
        const first = node.first ?? { from, to };
        if (isSolved(next, capacity)) return first;
        const key = boardKey(next);
        if (visited.has(key)) continue;
        visited.add(key);
        queue.push({ board: next, first });
        if (visited.size > maxVisited) break;
      }
      if (visited.size > maxVisited) break;
    }
  }
  // Never charge a hint for an arbitrary legal move. If the bounded search
  // cannot prove a completion route from the player's current board, report
  // no hint; the shop endpoint consumes inventory only after this succeeds.
  return null;
}

function getValidMoves(tubes: Tube[], capacity = CAPACITY): Move[] {
  const moves: Move[] = [];
  for (let from = 0; from < tubes.length; from++) {
    if (!tubes[from].length || (tubes[from].length === capacity && tubes[from].every(color => color === tubes[from][0]))) continue;
    for (let to = 0; to < tubes.length; to++) {
      if (from !== to && canPour(tubes[from], tubes[to], capacity)) moves.push({ from, to });
    }
  }
  return moves;
}

export function getLevelReward(level: number): number {
  if (!Number.isInteger(level) || level < 1) return 0;
  return Math.min(70, 25 + Math.floor((level - 1) / 10) * 5);
}
